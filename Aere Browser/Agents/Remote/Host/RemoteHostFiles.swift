//
//  RemoteHostFiles.swift
//  Aere Browser
//
//  (iPhone, 2026-12-25) Photos and files a phone sends for its next message (docs/features/chat-media.md, "From the iPhone"). They wait
//  here, in parts and then whole, until a message names them: then its chat gets copies of its own (`AgentPaneAttachmentStore`), and from
//  there they are files of the person's like any other. Nothing opens or runs them here.
//

import AereAgentKit
import AppKit
import ImageIO

@MainActor
final class RemoteHostFiles {
    static let shared = RemoteHostFiles()

    static let notThere = "Its files didn\u{2019}t arrive. Send it again."
    /// For each phone: those of a whole message, and a few of the next one.
    static let maxBytes = 12 * RemoteWire.maxSentFileBytes
    static let maxFiles = 4 * RemoteWire.maxSentFiles

    private struct Waiting {
        var file: AgentPaneAttachment
        var have = 0
        var used = Date()
    }
    private var waiting: [String: [UUID: Waiting]] = [:]

    /// Beside the chats' own: it goes with them when Aere starts again.
    private static var folder: URL { AgentPaneAttachmentStore.rootFolder.appendingPathComponent("From Phones", isDirectory: true) }

    /// A part came. The answer says how much is here, so one that came twice, or after one that got lost, does no harm.
    func take(_ part: RemoteFilePart, from device: String) -> RemoteFileState {
        guard part.total >= 0, part.total <= RemoteWire.maxSentFileBytes, part.from >= 0, part.data.count <= RemoteWire.maxPartBytes else {
            return RemoteFileState(have: 0, problem: "It\u{2019}s too big to send.")
        }
        if let known = waiting[device]?[part.file], known.file.byteCount == part.total, part.from != known.have || (part.data.isEmpty && part.total > 0) {
            waiting[device]?[part.file]?.used = Date()
            return RemoteFileState(have: known.have)
        }
        if waiting[device]?[part.file]?.file.byteCount != part.total {
            forget(part.file, of: device)
            guard part.from == 0 else { return RemoteFileState(have: 0) }
            makeRoom(for: part.total, of: device)
            guard let file = begin(part) else { return RemoteFileState(have: 0, problem: Self.cantKeep) }
            waiting[device, default: [:]][part.file] = Waiting(file: file)
        }
        guard var one = waiting[device]?[part.file], one.have + part.data.count <= part.total else { return RemoteFileState(have: 0, problem: Self.cantKeep) }
        do {
            let out = try FileHandle(forWritingTo: one.file.fileURL)
            defer { try? out.close() }
            // (Not at its end: a part that was only half written, say because the disk was full, is written over.)
            try out.seek(toOffset: UInt64(one.have))
            try out.write(contentsOf: part.data)
        } catch {
            forget(part.file, of: device)
            return RemoteFileState(have: 0, problem: Self.cantKeep)
        }
        one.have += part.data.count
        one.used = Date()
        if one.have == part.total, one.file.isImage { one.file.thumbnail = Self.thumbnail(of: one.file.fileURL) }
        waiting[device]?[part.file] = one
        return RemoteFileState(have: one.have)
    }

    /// As one that was picked on this Mac has.
    private static func thumbnail(of file: URL) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 240] as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width / 2, height: image.height / 2))
    }

    private static let cantKeep = "That Mac couldn\u{2019}t keep it. Its disk may be full."

    private func begin(_ part: RemoteFilePart) -> AgentPaneAttachment? {
        // A phone never takes the last of the disk, however many messages it sends.
        let free = try? AgentPaneAttachmentStore.rootFolder.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        if let free, free < Int64(part.total) + 2_000_000_000 { return nil }
        let folder = Self.folder.appendingPathComponent(UUID().uuidString, isDirectory: true), name = AgentPaneAttachmentStore.cleanName(part.name)
        let url = folder.appendingPathComponent(name)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil,
              FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return nil }
        return AgentPaneAttachment(id: part.file, name: name, mimeType: AgentPaneAttachmentStore.mimeType(forName: name), byteCount: part.total, fileURL: url)
    }

    /// Those of a message, in its order. Nil: not all of them are here, whole.
    func files(_ ids: [UUID]?, of device: String) -> [AgentPaneAttachment]? {
        guard let ids, !ids.isEmpty else { return [] }
        guard ids.count <= RemoteWire.maxSentFiles, Set(ids).count == ids.count else { return nil }
        let all = ids.compactMap { waiting[device]?[$0] }.filter { $0.have == $0.file.byteCount && FileManager.default.fileExists(atPath: $0.file.fileURL.path) }
        return all.count == ids.count ? all.map(\.file) : nil
    }

    /// The message with these was taken: its chat has its own.
    func areDone(_ ids: [UUID]?, of device: String) { for id in ids ?? [] { forget(id, of: device) } }

    func forget(device: String) { for id in (waiting[device] ?? [:]).keys { forget(id, of: device) } }

    private func forget(_ id: UUID, of device: String) {
        guard let gone = waiting[device]?.removeValue(forKey: id) else { return }
        try? FileManager.default.removeItem(at: gone.file.fileURL.deletingLastPathComponent())
        if waiting[device]?.isEmpty == true { waiting[device] = nil }
    }

    /// Those of messages that never came, the oldest first.
    private func makeRoom(for bytes: Int, of device: String) {
        let old = (waiting[device] ?? [:]).sorted { $0.value.used < $1.value.used }
        var count = old.count, all = old.reduce(bytes) { $0 + $1.value.file.byteCount }
        for (id, one) in old where count >= Self.maxFiles || all > Self.maxBytes || Date().timeIntervalSince(one.used) > 24 * 3600 {
            forget(id, of: device)
            count -= 1
            all -= one.file.byteCount
        }
    }
}
