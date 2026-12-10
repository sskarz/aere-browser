//
//  EaselImageStore.swift
//  Aere Browser
//
//  (M15b) Web clip snapshots live as PNG files, not inside the Easel's JSON:
//
//    <storage root>/EaselImages/<profile id>/<easel id>/<clip id>.png
//
//  so saving a document (every stroke, every keystroke) no longer rewrites the pictures, and undo snapshots cost
//  a file name instead of a copy of the image. All file work runs on one serial queue, so a write that was
//  enqueued before a read or a prune is always done first. Files that neither the document nor its undo history
//  mention are pruned; deleting an Easel removes its folder, deleting a profile removes the profile's folder.
//  Documents saved before M15b carry the PNG inline (`Clip.image`); the store moves those out when it opens
//  (`AereStore.moveEaselImagesToFiles`).
//

import AppKit
import CoreGraphics
import Foundation
import ImageIO

nonisolated final class EaselImageStore: @unchecked Sendable {
    let root: URL
    private let queue = DispatchQueue(label: "com.sanskarthapa.AereBrowser.easelImages", qos: .utility)

    /// The folder name under the storage root.
    static let folderName = "EaselImages"
    /// A snapshot larger than this isn't kept (a clip is a 320 pt wide picture; real ones are far smaller).
    static let maxImageBytes = 4 * 1024 * 1024

    init(root: URL) {
        self.root = root
    }

    convenience init(storageRoot: URL) {
        self.init(root: storageRoot.appendingPathComponent(Self.folderName, isDirectory: true))
    }

    // MARK: Paths

    static func folder(root: URL, profileID: UUID, easelID: UUID) -> URL {
        root.appendingPathComponent(profileID.uuidString, isDirectory: true)
            .appendingPathComponent(easelID.uuidString, isDirectory: true)
    }

    /// The file name a clip's picture is stored under.
    static func fileName(for clipID: UUID) -> String { "\(clipID.uuidString).png" }

    /// Only names this store writes are ever read or deleted (a document is data; a "../" name must not escape).
    static func isValidFileName(_ name: String) -> Bool {
        guard name.hasSuffix(".png") else { return false }
        return UUID(uuidString: String(name.dropLast(4))) != nil
    }

    func folder(profileID: UUID, easelID: UUID) -> URL {
        Self.folder(root: root, profileID: profileID, easelID: easelID)
    }

    func url(profileID: UUID, easelID: UUID, fileName: String) -> URL? {
        guard Self.isValidFileName(fileName) else { return nil }
        return folder(profileID: profileID, easelID: easelID).appendingPathComponent(fileName, isDirectory: false)
    }

    // MARK: Writing

    /// Writes `data` (a PNG) for a clip; the name to put in the document is returned at once.
    @discardableResult
    func write(_ data: Data, profileID: UUID, easelID: UUID, clipID: UUID) -> String? {
        guard data.count <= Self.maxImageBytes else { return nil }
        let name = Self.fileName(for: clipID)
        let folder = folder(profileID: profileID, easelID: easelID)
        queue.async {
            Self.writeNow(data, to: folder.appendingPathComponent(name, isDirectory: false))
        }
        return name
    }

    /// Synchronous write (the store's migration, on the store queue).
    @discardableResult
    static func writeNow(_ data: Data, to file: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    // MARK: Reading

    /// Decodes a clip's picture off the main thread; `completion` runs on the main queue (nil if it is missing).
    func loadImage(at file: URL, completion: @escaping @MainActor @Sendable (CGImage?) -> Void) {
        queue.async {
            let image = CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
            let box = UncheckedImage(image: image)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { completion(box.image) }
            }
        }
    }

    /// Whether a clip's file exists (tests), after earlier writes finished.
    func fileExists(_ file: URL) -> Bool {
        queue.sync { FileManager.default.fileExists(atPath: file.path) }
    }

    /// The files in an Easel's folder (tests), after earlier work finished.
    func fileNames(profileID: UUID, easelID: UUID) -> [String] {
        let folder = folder(profileID: profileID, easelID: easelID)
        return queue.sync {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        }
    }

    // MARK: Pruning

    /// (#362) A damaged document's kept bytes: `damaged-<ms>.json` in the Easel's folder (never a picture name, so
    /// never pruned; removed with the Easel).
    static let damagedPrefix = "damaged-"

    /// Picture names a damaged copy mentions (`<uuid>.png`), so pruning keeps them for it.
    static func pictureNames(inDamaged data: Data) -> Set<String> {
        let text = String(decoding: data, as: UTF8.self)
        guard let pattern = try? NSRegularExpression(pattern: "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\\.png")
        else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return Set(pattern.matches(in: text, range: range).compactMap { match in
            Range(match.range, in: text).map { String(text[$0]) }
        }.filter(isValidFileName))
    }

    /// Deletes every picture of the Easel that `keep` doesn't name (nor a kept damaged copy, #362).
    func prune(profileID: UUID, easelID: UUID, keep: Set<String>) {
        let folder = folder(profileID: profileID, easelID: easelID)
        queue.async {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            var keep = keep
            for name in names where name.hasPrefix(Self.damagedPrefix) && name.hasSuffix(".json") {
                if let data = try? Data(contentsOf: folder.appendingPathComponent(name, isDirectory: false)) {
                    keep.formUnion(Self.pictureNames(inDamaged: data))
                }
            }
            for name in names where Self.isValidFileName(name) && !keep.contains(name) {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name, isDirectory: false))
            }
            if keep.isEmpty, (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }

    func removeEasel(profileID: UUID, easelID: UUID) {
        let folder = folder(profileID: profileID, easelID: easelID)
        queue.async { try? FileManager.default.removeItem(at: folder) }
    }

    /// (Separate profiles QA, #657) An Easel moved to another profile (its Space changed profile) takes its pictures
    /// along: the folder is keyed by profile, so left behind they would be unreadable there and deleted with the old
    /// profile.
    func moveEasel(_ easelID: UUID, from oldProfileID: UUID, to newProfileID: UUID) {
        guard oldProfileID != newProfileID else { return }
        let source = folder(profileID: oldProfileID, easelID: easelID)
        let target = folder(profileID: newProfileID, easelID: easelID)
        queue.async {
            let fm = FileManager.default
            guard fm.fileExists(atPath: source.path) else { return }
            try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
            try? fm.removeItem(at: target)
            try? fm.moveItem(at: source, to: target)
        }
    }

    func removeProfile(_ profileID: UUID) {
        let folder = root.appendingPathComponent(profileID.uuidString, isDirectory: true)
        queue.async { try? FileManager.default.removeItem(at: folder) }
    }

    /// Waits for every enqueued write and delete (tests).
    func drain() { queue.sync {} }

    private struct UncheckedImage: @unchecked Sendable {
        let image: CGImage?
    }
}

extension EaselDocument {
    /// The picture files the document refers to.
    var imageFiles: Set<String> {
        Set(clips.compactMap(\.imageFile))
    }

    /// A cheap size estimate (no encoding) for bounding the stored undo history.
    var estimatedBytes: Int {
        var total = 64
        for text in texts { total += text.text.utf8.count + 120 }
        for stroke in strokes { total += 60 + stroke.points.count * 7 + (stroke.pressures?.count ?? 0) * 5 }
        for clip in clips { total += 200 + clip.url.utf8.count + clip.title.utf8.count + (clip.image?.count ?? 0) * 4 / 3 }
        return total
    }
}
