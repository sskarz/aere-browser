//
//  MacTerminals.swift
//  Aere Browser
//
//  (Screen and terminal, 2026-12-29) The terminals of this Mac (`TerminalRoom`): the person's own shell, as Terminal would start it, in a
//  chat's folder or in their home. The person here opens them beside a chat; one of their devices does if it was allowed that
//  (`RemoteHostGrants`). Nothing of Aere's own is in their environment, and agents have no way to them.
//

import AereAgentKit
import Darwin
import Foundation

@MainActor
final class MacTerminals {
    static let shared = MacTerminals()
    /// The list, or what runs in one.
    static let didChange = Notification.Name("aere.terminals.didChange")

    let room = TerminalRoom(nameOf: { MacTerminals.name(of: $0) }, launch: { MacTerminals.launch(in: $0, size: $1) })
    /// The person's own way to them, like a device's but without a line.
    private let desk = LocalDesk()

    private init() {
        room.onChange = {
            NotificationCenter.default.post(name: Self.didChange, object: nil)
            RemoteHost.shared.terminalsChanged()
        }
    }

    var list: [RemoteTerminal] { room.terminals }
    /// Something runs in one that an end of Aere would cut off.
    var isBusy: Bool { list.contains(where: \.isBusy) }

    // MARK: Opening

    func open(_ opening: RemoteTerminalOpening, on end: RemoteBytesEnd, for device: String?) -> RemoteBytesProblem? {
        room.open(opening, on: end, owner: device) { Self.place(for: opening.chat, in: opening.project, isOwn: device == nil) }
    }

    /// For a page of this window.
    func open(_ opening: RemoteTerminalOpening) -> RemoteBytesEnd { desk.open(opening) }

    /// A device names a chat or a project and never a folder. Nil: that isn't here. `isOwn`: for the page of this Mac, which also shows an
    /// archived project.
    static func place(for chat: UUID?, in project: UUID? = nil, isOwn: Bool = false) -> TerminalRoom.Place? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard chat != nil || project != nil else { return .init(folder: home, name: "~") }
        guard let found = chat.flatMap(RemoteHostChats.find) else {
            // Nobody has written to its coordinator yet.
            guard let project, let there = AereProjects.project(project), isOwn || !there.isArchived else { return nil }
            guard let folder = there.folders.first?.url.path, AgentWorkplaceMemory.isFolder(folder) else { return .init(folder: home, name: "~") }
            return .init(folder: folder, name: (folder as NSString).abbreviatingWithTildeInPath)
        }
        // A chat without a folder has one of its own, where its agent works.
        let folder: String? = switch found {
        case .live(let chat): chat.workplace.workingFolder?.path ?? chat.sessionWorkingFolder
        case .saved(let record): record.cwd
        case .asleep(let saved): saved.cwd
        }
        guard let folder, AgentWorkplaceMemory.isFolder(folder) else { return .init(folder: home, name: "~") }
        return .init(folder: folder, name: (folder as NSString).abbreviatingWithTildeInPath)
    }

    private static func launch(in folder: String, size: RemoteTerminalSize) -> TerminalShell.Launch? {
        let helper = AgentBridgePeerRule.embeddedHelperURL.path
        guard AereSettings.shared.agentsEnabled, FileManager.default.isExecutableFile(atPath: helper), let user = getpwuid(getuid()) else { return nil }
        let shell = user.pointee.pw_shell.map { String(cString: $0) } ?? ""
        return .init(helper: helper, shell: shell.isEmpty ? "/bin/zsh" : shell, folder: folder,
                     environment: environment(home: String(cString: user.pointee.pw_dir), user: String(cString: user.pointee.pw_name), shell: shell), size: size)
    }

    /// What Terminal gives a shell; the rest comes from the person's own start-up files. Nothing else of this app's.
    nonisolated static func environment(home: String, user: String, shell: String, from own: [String: String] = ProcessInfo.processInfo.environment,
                                        locale: Locale = .current) -> [String: String] {
        var all = ["HOME": home, "USER": user, "LOGNAME": user, "SHELL": shell.isEmpty ? "/bin/zsh" : shell, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                   "TERM": "xterm-256color", "COLORTERM": "truecolor", "TERM_PROGRAM": "Aere"]
        for key in ["TMPDIR", "SSH_AUTH_SOCK", "__CF_USER_TEXT_ENCODING"] { all[key] = own[key] }
        let language = locale.language.languageCode?.identifier, region = locale.region?.identifier
        let name = language.flatMap { language in region.map { "\(language)_\($0).UTF-8" } }
        // One macOS has no such locale for would make every program complain.
        all["LANG"] = name.flatMap { FileManager.default.fileExists(atPath: "/usr/share/locale/\($0)") ? $0 : nil } ?? "en_US.UTF-8"
        return all
    }

    private static func name(of process: pid_t) -> String? {
        var name = [CChar](repeating: 0, count: 256)
        guard proc_name(process, &name, UInt32(name.count)) > 0 else { return nil }
        return String(cString: name)
    }

    // MARK: The end

    /// The person closed it, here or on a device.
    func close(_ terminal: UUID) { room.close(terminal) }
    /// The device was removed, or may not any more: what it opened ends with that.
    func closeAll(of device: String) { room.closeAll(of: device) }
    /// These chats are deleted for good, or this project.
    func closeAll(in chats: [UUID], project: UUID? = nil) { room.closeAll(in: Set(chats), project: project) }
    /// The chat goes on under another key.
    func move(from old: UUID, to new: UUID) { room.move(from: old, to: new) }
    /// No device may come in any more.
    func closeAllOfDevices() { room.closeAllOfDevices() }
    /// Aere quits, or its agents were switched off.
    func closeAll() { room.closeAll() }
}

/// Both ends of streams within this app: the page of a terminal is the same whether its shell runs here or on another Mac.
@MainActor
private final class LocalDesk {
    private lazy var page = RemoteBytesDesk { [weak self] stream, message in self?.pass { $0.host.hearOpener(message, on: stream) } }
    private lazy var host: RemoteBytesDesk = {
        let desk = RemoteBytesDesk { [weak self] stream, message in self?.pass { $0.page.hear(message, on: stream) } }
        desk.mayUse = { $0 == .terminal }
        desk.onOpen = { end, what in
            guard let opening = RemoteWire.read(RemoteTerminalOpening.self, from: Data(what.utf8)) else { return .refused }
            return MacTerminals.shared.open(opening, on: end, for: nil)
        }
        return desk
    }()

    func open(_ opening: RemoteTerminalOpening) -> RemoteBytesEnd { page.open(.terminal, opening) }

    /// Later and in order, as on a line: neither side is called from within its own call.
    private func pass(_ message: @escaping @MainActor (LocalDesk) -> Void) {
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { if let self { message(self) } } }
    }
}
