//
//  PhoneFiles.swift
//  AerePhoneKit
//
//  (iPhone, 2026-12-25) Photos and files that go with a message (docs/features/chat-media.md, "From the iPhone"). The app keeps a copy of
//  each from the moment it was picked until the chat shows it: the message may wait for its Mac, or be changed and sent again.
//

import AereAgentKit
import Foundation

/// One of them, as it is kept with a message that is being written or is on its way.
public nonisolated struct PhoneFile: Codable, Equatable, Hashable, Identifiable, Sendable {
    /// Its Mac calls it that too.
    public let id: UUID
    public let name: String
    public let bytes: Int
    /// A picture's or video's own size, upright.
    public var width: Double?
    public var height: Double?

    public var size: CGSize? { width.flatMap { width in height.map { CGSize(width: width, height: $0) } } }
}

/// Where the copies are: a folder for each.
public nonisolated struct PhoneFiles: Sendable {
    public enum Problem: Error, Equatable {
        case tooBig, unreadable
        /// For the person. `name`: of the file, where it is known.
        public func words(_ name: String?) -> String {
            let name = name.map { "\u{201C}\(PhoneFiles.clean($0))\u{201D}" }
            return switch self {
            case .tooBig: "\(name ?? "It") is over 50 MB, too big to send."
            case .unreadable: "\(name ?? "It") couldn\u{2019}t be read."
            }
        }
    }

    let folder: URL

    private func place(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString, isDirectory: true) }
    public func url(of file: PhoneFile) -> URL { place(file.id).appendingPathComponent(file.name) }
    /// A small picture of it, a JPEG. There may be none.
    public func smallURL(of file: PhoneFile) -> URL { place(file.id).appendingPathComponent(Self.small) }
    private static let small = ".small.jpg"

    /// Takes a copy of the file at `source`, or moves it here.
    public func add(_ source: URL, as id: UUID = UUID(), name: String, moves: Bool = false, size: CGSize? = nil, small: Data? = nil) throws -> PhoneFile {
        let values = try? source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true, let bytes = values?.fileSize else { throw Problem.unreadable }
        return try add(id, name, bytes, size, small) { to in
            if moves { try FileManager.default.moveItem(at: source, to: to) } else { try FileManager.default.copyItem(at: source, to: to) }
        }
    }

    public func add(_ data: Data, as id: UUID = UUID(), name: String, size: CGSize? = nil, small: Data? = nil) throws -> PhoneFile {
        try add(id, name, data.count, size, small) { try data.write(to: $0) }
    }

    private func add(_ id: UUID, _ name: String, _ bytes: Int, _ size: CGSize?, _ small: Data?, write: (URL) throws -> Void) throws -> PhoneFile {
        guard bytes <= RemoteWire.maxSentFileBytes else { throw Problem.tooBig }
        let file = PhoneFile(id: id, name: Self.clean(name), bytes: bytes, width: size.map { Double($0.width) }, height: size.map { Double($0.height) })
        do {
            try FileManager.default.createDirectory(at: place(file.id), withIntermediateDirectories: true)
            try write(url(of: file))
        } catch {
            remove([file])
            throw Problem.unreadable
        }
        try? small?.write(to: smallURL(of: file))
        return file
    }

    /// No folders in it, not hidden, and not too long for a file.
    static func clean(_ name: String) -> String {
        let plain = name.map { "/:\\\n\r\t\0".contains($0) ? " " : $0 }
        let words = String(plain).trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.controlCharacters))
        guard !words.isEmpty else { return "File" }
        guard words.count > 80 else { return words }
        let end = (words as NSString).pathExtension
        return String(words.prefix(70)).trimmingCharacters(in: CharacterSet(charactersIn: ". ")) + (end.isEmpty || end.count > 9 ? "" : "." + end)
    }

    public func remove(_ files: [PhoneFile]) { for file in files { try? FileManager.default.removeItem(at: place(file.id)) } }

    /// Picked more than a week ago.
    func isOld(_ file: PhoneFile) -> Bool {
        guard let day = try? FileManager.default.attributesOfItem(atPath: url(of: file).path)[.modificationDate] as? Date else { return true }
        return Date().timeIntervalSince(day) > 7 * 24 * 3600
    }

    /// All but these go: the app was ended before it could tidy up.
    func keepOnly(_ kept: Set<UUID>) {
        for one in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            guard let id = UUID(uuidString: one.lastPathComponent), !kept.contains(id) else { continue }
            try? FileManager.default.removeItem(at: one)
        }
    }
}

/// How large the next part is. A slow line gets small ones, so that what is said comes through between them.
nonisolated struct PhonePartSize {
    private(set) var bytes = 64 * 1024
    mutating func took(_ seconds: Double) {
        if seconds < 0.6 { bytes = min(bytes * 2, RemoteWire.maxPartBytes) } else if seconds > 3 { bytes = max(bytes / 2, 16 * 1024) }
    }
}
