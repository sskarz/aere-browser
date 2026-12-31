//
//  AgentPaneAttachments.swift
//  Aere Browser
//
//  (Chat redesign, 2026-12-12) Files the person adds to a message: picked with + ▸ Photos and files, dropped on the
//  pane, pasted into the composer, or a screenshot of the current page. Each is copied into the chat's own folder
//  (`<Caches>/<storage folder>/Agent Attachments/<chat>/`, 0700) so the agent reads Aere's copy, never the original,
//  and the folder goes when the chat closes (and leftovers from a crash at the next launch).
//
//  Limits: 10 files a message, 50 MB a file, regular files only (no folders, devices or packages). Images up to 5 MB
//  travel inline to agents that see images; small UTF-8 text files (256 KB) as embedded text; anything else as a link
//  to the copy (see `AgentChatContent.attachment`).
//

import AereAgentKit
import AppKit
import Foundation
import UniformTypeIdentifiers

/// One attached file (the copy).
struct AgentPaneAttachment: Identifiable, Equatable {
    let id: UUID
    var name: String
    var mimeType: String
    var byteCount: Int
    var fileURL: URL
    var thumbnail: NSImage?
    /// (2026-12-17) Long text the person pasted (its line count): a "Pasted text · 42 lines" chip in the composer. Its
    /// words go into the message itself when it is sent (`AgentPastedText.inline`), not as a file.
    var pastedLines: Int? = nil
    /// Set for attachments hosted on another Mac (`aere-sent://<uuid>`), fetched over `RemoteRequest.media`.
    var remoteTarget: String? = nil

    var isImage: Bool { mimeType.hasPrefix("image/") }
    var isPastedText: Bool { pastedLines != nil }
    var isRemote: Bool { remoteTarget != nil }

    static func == (a: AgentPaneAttachment, b: AgentPaneAttachment) -> Bool {
        a.id == b.id && a.name == b.name && a.fileURL == b.fileURL && a.byteCount == b.byteCount && a.remoteTarget == b.remoteTarget
    }

    /// The prompt block (reads the copy: the image's bytes, or a small text file's text).
    func content() -> AgentChatContent {
        var imageData: Data?
        var text: String?
        if AgentChatAttachment.inlineImageTypes.contains(mimeType.lowercased()), byteCount <= AgentChatAttachment.maxInlineImageBytes {
            imageData = try? Data(contentsOf: fileURL)
        } else if !isImage, byteCount <= AgentChatAttachment.maxInlineTextBytes, Self.looksLikeText(mimeType: mimeType),
                  let data = try? Data(contentsOf: fileURL), !data.contains(0), let string = String(data: data, encoding: .utf8) {
            text = string
        }
        return .attachment(AgentChatAttachment(fileURL: fileURL, name: name, mimeType: mimeType, byteCount: byteCount,
                                               imageData: imageData, text: text))
    }

    static func looksLikeText(mimeType: String) -> Bool {
        if mimeType.hasPrefix("text/") { return true }
        return ["application/json", "application/xml", "application/javascript", "application/x-sh", "application/x-yaml",
                "application/toml", "application/sql", "application/x-swift"].contains(mimeType)
    }

    /// A short size for people ("240 KB").
    var sizeText: String { ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file) }

    /// The chip's two lines: "Pasted text" / "42 lines" for pasted text, else the name / "PNG · 240 KB".
    /// Pasted texts are told apart like Claude Code's #1, #2: "Pasted text", "Pasted text 2" (their file names).
    var chipTitle: String { isPastedText ? (name as NSString).deletingPathExtension : name }
    var chipDetail: String {
        guard let pastedLines else { return "\(kindText) · \(sizeText)" }
        return pastedLines == 1 ? "1 line · \(sizeText)" : "\(pastedLines) lines · \(sizeText)"
    }

    /// The kind for people ("PNG", "PDF", "Swift").
    var kindText: String {
        let ext = (name as NSString).pathExtension
        return ext.isEmpty ? (isImage ? "Image" : "File") : ext.uppercased()
    }
}

/// (Nightly review) Files on their way from one new chat box to the next (`AgentPaneAttachmentStore.handOverPending`).
struct AgentPaneCarriedFiles {
    let folder: URL
    var files: [AgentPaneAttachment]

    /// Nothing will take them: the holding folder (and any file still in it) goes.
    func discard() { try? FileManager.default.removeItem(at: folder) }
}

@MainActor
final class AgentPaneAttachmentStore {
    nonisolated static let maxFiles = 10
    static let maxFileBytes = 50 * 1024 * 1024

    enum Refusal: LocalizedError, Equatable {
        case tooMany, tooBig(String), notAFile(String), unreadable(String)
        var errorDescription: String? {
            switch self {
            case .tooMany: return "One message can carry up to \(AgentPaneAttachmentStore.maxFiles) files."
            case .tooBig(let name): return "\(name) is over 50 MB, too big to attach."
            case .notAFile(let name): return "\(name) is a folder or a special file; attach the files inside it instead."
            case .unreadable(let name): return "Aere couldn't read \(name)."
            }
        }
    }

    /// Waiting to be sent with the next message.
    private(set) var pending: [AgentPaneAttachment] = []
    private var folderURL: URL?
    private let chatID = UUID()

    static var rootFolder: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent(AereBuildIdentity.current.storageFolderName, isDirectory: true)
            .appendingPathComponent("Agent Attachments", isDirectory: true)
    }

    /// Removes every chat folder (at launch: none can be in use yet).
    static func removeLeftovers() {
        try? FileManager.default.removeItem(at: rootFolder)
    }

    private func folder() throws -> URL {
        if let folderURL { return folderURL }
        let url = Self.rootFolder.appendingPathComponent(chatID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        folderURL = url
        return url
    }

    /// A name not yet used in the folder ("shot.png", "shot 2.png").
    private func freeURL(for name: String) throws -> URL {
        let folder = try folder()
        let clean = Self.cleanName(name)
        let base = (clean as NSString).deletingPathExtension
        let ext = (clean as NSString).pathExtension
        var candidate = folder.appendingPathComponent(clean)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return candidate
    }

    /// A file name safe to write: no slashes, no leading dot, no control characters, at most 120 characters.
    static func cleanName(_ name: String) -> String {
        var out = String(name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && $0 != "/" && $0 != ":" }
            .map(Character.init))
        while out.hasPrefix(".") { out.removeFirst() }
        out = out.trimmingCharacters(in: .whitespaces)
        if out.isEmpty { out = "Attachment" }
        if out.count > 120 {
            let ext = (out as NSString).pathExtension
            out = String(out.prefix(100)) + (ext.isEmpty ? "" : ".\(ext)")
        }
        return out
    }

    static func mimeType(forName name: String) -> String {
        let ext = (name as NSString).pathExtension
        if let type = UTType(filenameExtension: ext) {
            if let mime = type.preferredMIMEType { return mime }
            if type.conforms(to: .sourceCode) || type.conforms(to: .plainText) { return "text/plain" }
        }
        return "application/octet-stream"
    }

    /// Copies a file the person picked or dropped.
    @discardableResult
    func add(fileURL source: URL) throws -> AgentPaneAttachment {
        guard pending.count < Self.maxFiles else { throw Refusal.tooMany }
        let name = source.lastPathComponent
        let values = try? source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isPackageKey])
        guard values?.isRegularFile == true, values?.isPackage != true else { throw Refusal.notAFile(name) }
        if let size = values?.fileSize, size > Self.maxFileBytes { throw Refusal.tooBig(name) }
        guard let data = try? Data(contentsOf: source, options: [.mappedIfSafe]) else { throw Refusal.unreadable(name) }
        guard data.count <= Self.maxFileBytes else { throw Refusal.tooBig(name) }
        return try add(data: data, name: name, mimeType: Self.mimeType(forName: name))
    }

    /// (2026-12-17) Long pasted text (`AgentPastedText.folds`): kept as a text file in the chat's folder, shown as a
    /// "Pasted text" chip.
    @discardableResult
    func addPastedText(_ text: String) throws -> AgentPaneAttachment {
        try add(data: Data(text.utf8), name: "Pasted text.txt", mimeType: "text/plain", pastedLines: AgentPastedText.lineCount(text))
    }

    /// Writes bytes Aere has (a pasted image, a page screenshot).
    @discardableResult
    func add(data: Data, name: String, mimeType: String, pastedLines: Int? = nil) throws -> AgentPaneAttachment {
        guard pending.count < Self.maxFiles else { throw Refusal.tooMany }
        guard data.count <= Self.maxFileBytes else { throw Refusal.tooBig(name) }
        let url = try freeURL(for: name)
        try data.write(to: url, options: [.withoutOverwriting])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        var attachment = AgentPaneAttachment(id: UUID(), name: url.lastPathComponent, mimeType: mimeType, byteCount: data.count,
                                             fileURL: url, thumbnail: nil, pastedLines: pastedLines)
        if attachment.isImage, let image = NSImage(data: data) { attachment.thumbnail = Self.thumbnail(image) }
        pending.append(attachment)
        return attachment
    }

    /// A small copy for the composer and the transcript (so a 40 MB photo isn't kept in memory).
    static func thumbnail(_ image: NSImage, side: CGFloat = 120) -> NSImage {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return image }
        let scale = min(1, side / max(size.width, size.height))
        let target = NSSize(width: max(1, size.width * scale), height: max(1, size.height * scale))
        // Drawn once into a bitmap of the small size: a drawing-handler image would keep the original alive.
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(target.width * 2), pixelsHigh: Int(target.height * 2),
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return image }
        bitmap.size = target
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: NSRect(origin: .zero, size: target), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        let small = NSImage(size: target)
        small.addRepresentation(bitmap)
        return small
    }

    func remove(_ id: UUID) {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        let gone = pending.remove(at: index)
        try? FileManager.default.removeItem(at: gone.fileURL)
    }

    /// (2026-12-17, queueing) The files of queued messages taken back into the box: waiting again, ahead of what waits.
    /// (Review) Answers the files past `maxFiles` that the box can't hold (still on disk), so the chat can name them.
    @discardableResult
    func putBack(_ files: [AgentPaneAttachment]) -> [AgentPaneAttachment] {
        guard !files.isEmpty else { return [] }
        return fill(with: files + pending)
    }

    /// `all` becomes what waits, up to `maxFiles`; answers the rest.
    private func fill(with all: [AgentPaneAttachment]) -> [AgentPaneAttachment] {
        pending = Array(all.prefix(Self.maxFiles))
        return Array(all.dropFirst(Self.maxFiles))
    }

    /// (Review) What the chat says when files couldn't go back into the box. Nil when none were left out.
    static func leftOutNotice(_ files: [AgentPaneAttachment]) -> String? {
        guard !files.isEmpty else { return nil }
        let names = files.map(\.name).joined(separator: ", ")
        return files.count == 1
            ? "\(names) didn't fit back in the box (\(maxFiles) files at most): attach it again to send it."
            : "\(files.count) files didn't fit back in the box (\(maxFiles) at most): \(names). Attach them again to send them."
    }

    /// (2026-12-17, queueing) A queued message was removed before it went: its copies go.
    func discard(_ files: [AgentPaneAttachment]) {
        for file in files where !pending.contains(where: { $0.id == file.id }) { try? FileManager.default.removeItem(at: file.fileURL) }
    }

    /// The files go with a message: they stay on disk (the agent may read them later in the chat) but leave `pending`.
    func takePending() -> [AgentPaneAttachment] {
        defer { pending = [] }
        return pending
    }

    /// (Review) Files `takePending` gave a message that never went (its chat couldn't start): back in the box, ahead of
    /// any added since, while they are still on disk.
    /// (Review) Answers the files past `maxFiles` that the box can't hold, like `putBack`.
    @discardableResult
    func giveBack(_ files: [AgentPaneAttachment]) -> [AgentPaneAttachment] {
        let back = files.filter { file in
            FileManager.default.fileExists(atPath: file.fileURL.path) && !pending.contains(where: { $0.id == file.id })
        }
        guard !back.isEmpty else { return [] }
        return fill(with: back + pending)
    }

    /// (Nightly review) A new chat box starting again hands its files to the next box without reading them: each moves
    /// (a rename, no copy) into a holding folder, keeping its thumbnail. Nil when there is nothing to hand over.
    func handOverPending() -> AgentPaneCarriedFiles? {
        let carried = Self.carry(pending)
        if carried != nil { pending = [] }
        return carried
    }

    private static func carry(_ files: [AgentPaneAttachment]) -> AgentPaneCarriedFiles? {
        guard !files.isEmpty else { return nil }
        let holding = rootFolder.appendingPathComponent(carriedName + UUID().uuidString, isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: holding, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])) != nil else { return nil }
        var moved: [AgentPaneAttachment] = []
        for var file in files {
            let target = holding.appendingPathComponent(file.fileURL.lastPathComponent)
            guard (try? FileManager.default.moveItem(at: file.fileURL, to: target)) != nil else { continue }
            file.fileURL = target
            moved.append(file)
        }
        return AgentPaneCarriedFiles(folder: holding, files: moved)
    }
    private static let carriedName = "Carried "

    /// (iPhone) The files of a message from another device that didn't go: out of this chat's folder, which goes with the chat.
    func setAside(_ files: [AgentPaneAttachment]) -> [AgentPaneAttachment] { Self.carry(files)?.files ?? [] }

    /// Another chat has copies of them. (Those `setAside` didn't move stay.)
    static func discardSetAside(_ files: [AgentPaneAttachment]) {
        for folder in Set(files.map { $0.fileURL.deletingLastPathComponent() }) where folder.lastPathComponent.hasPrefix(carriedName) {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// (Nightly review) Takes files another box handed over: they move into this chat's folder (no read, no new
    /// thumbnail). The holding folder goes.
    func adopt(_ carried: AgentPaneCarriedFiles) {
        for var file in carried.files where pending.count < Self.maxFiles {
            guard let url = try? freeURL(for: file.name),
                  (try? FileManager.default.moveItem(at: file.fileURL, to: url)) != nil else { continue }
            file.fileURL = url
            file.name = url.lastPathComponent
            pending.append(file)
        }
        carried.discard()
    }

    /// (2026-12-17) Copies of files another chat sent (a message the coordinator forwards), in this chat's folder, so
    /// they stay while this chat does. Not added to `pending`. A file that can't be copied is left out.
    func copies(of files: [AgentPaneAttachment]) -> [AgentPaneAttachment] {
        files.compactMap { file in
            guard let url = try? freeURL(for: file.name),
                  (try? FileManager.default.copyItem(at: file.fileURL, to: url)) != nil else { return nil }
            var copy = file
            copy.fileURL = url
            copy.name = url.lastPathComponent
            return copy
        }
    }

    /// Folders of the chats this one took over from (another agent was picked): what was sent there shows here too.
    private var inherited: [URL] = []

    func inherit(from other: AgentPaneAttachmentStore) {
        inherited += other.inherited + [other.folderURL].compactMap { $0 }
        (other.inherited, other.folderURL) = ([], nil)
    }

    /// The chat ended: its folder goes.
    func removeAll() {
        pending = []
        inherited.forEach { try? FileManager.default.removeItem(at: $0) }
        inherited = []
        if let folderURL { try? FileManager.default.removeItem(at: folderURL) }
        folderURL = nil
    }

    /// What the pasteboard (a paste or a drop) offers as files: file URLs, else image data. Plain text is not a file.
    static func readFiles(from pasteboard: NSPasteboard) -> (urls: [URL], images: [(Data, String)]) {
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if !urls.isEmpty { return (urls, []) }
        if let png = pasteboard.data(forType: .png) { return ([], [(png, "png")]) }
        if let tiff = pasteboard.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            return ([], [(png, "png")])
        }
        // (2026-12-17) Any other picture AppKit reads (a JPEG or HEIC copied from another app).
        if NSImage.canInit(with: pasteboard), let image = NSImage(pasteboard: pasteboard), let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
            return ([], [(png, "png")])
        }
        return ([], [])
    }

    static let pasteboardTypes: [NSPasteboard.PasteboardType] = [.fileURL, .png, .tiff]
}

/// (2026-12-17, Sanskar: "something long like this terminal output should be truncated in the message like how Claude
/// Code handles it") Long pasted text folds into a "Pasted text · 42 lines" chip instead of filling the chat box, like
/// Claude Code's `[Pasted text #1 +42 lines]`, and a long message shows folded in the chat (`AgentPaneUserRow`). The
/// agent still gets every word: when the message goes, each pasted text joins the message's own text.
enum AgentPastedText {
    /// Claude Code folds a paste over 800 characters; Aere also folds one of more than 10 lines.
    static let foldCharacters = 800
    static let foldLines = 10
    /// Pasted text bigger than this goes as a file the agent reads (the attachment limits), not in the message.
    static let maxInlineBytes = AgentChatAttachment.maxInlineTextBytes

    /// Lines in `text` (newline bytes, so a multi-megabyte paste is one quick pass; a last newline isn't a line).
    static func lineCount(_ text: String) -> Int {
        var count = 0
        var sawText = false
        var pendingBreaks = 0
        for byte in text.utf8 {
            if byte == 0x0A {
                pendingBreaks += 1
            } else if byte != 0x0D {
                if !sawText { sawText = true; count = 1; pendingBreaks = 0 }
                count += pendingBreaks
                pendingBreaks = 0
            }
        }
        return count
    }

    /// Whether pasting `text` into a box that holds `current` folds it into a chip. A slash command pasted into an
    /// empty box stays text (Claude Code folding one made it a plain message), and so do blanks.
    static func folds(_ text: String, into current: String) -> Bool {
        let lines = lineCount(text)
        guard text.utf8.count > foldCharacters || lines > foldLines else { return false }
        // (Bytes first: cheap.) A short paste of many-byte characters isn't long.
        guard text.count > foldCharacters || lines > foldLines else { return false }
        guard text.contains(where: { !$0.isWhitespace }) else { return false }
        if current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.hasPrefix("/"), lines == 1 { return false }
        return true
    }

    /// Whether a composer file is pasted text that will go in the message's own text (not as a file).
    static func goesInline(_ file: AgentPaneAttachment) -> Bool { file.isPastedText && file.byteCount <= maxInlineBytes }

    /// The message's text with the pasted texts after it (each in its own paragraph), and the files that still go as
    /// files (other attachments, and pasted text too big to send inline). `typed`: (Nightly SEC-G3) what the person typed
    /// themselves when pasted words joined it (nil: nothing was pasted), so a pasted page is never taken for their words.
    static func inline(_ text: String, files: [AgentPaneAttachment]) -> (text: String, files: [AgentPaneAttachment], typed: String?) {
        var parts = text.isEmpty ? [] : [text]
        var rest: [AgentPaneAttachment] = []
        for file in files {
            guard goesInline(file), let data = try? Data(contentsOf: file.fileURL),
                  let pasted = String(data: data, encoding: .utf8) else {
                rest.append(file)
                continue
            }
            let body = pasted.trimmingCharacters(in: .newlines)
            if !body.isEmpty { parts.append(body) }
        }
        let pasted = parts.count > (text.isEmpty ? 0 : 1)
        return (parts.joined(separator: "\n\n"), rest, pasted ? text : nil)
    }

    // MARK: Showing a long message folded

    /// A message longer than this shows folded in the chat with "Show all".
    static let foldedLines = 12
    static let foldedCharacters = 1200

    /// The folded part of `text` (nil: it shows whole): its first lines, a very long line cut at a word.
    /// The "…" stands on its own line when the fold falls between lines (so it doesn't read as the text's own), and
    /// ends the line when a long line is cut. `hiddenLines`: the lines not shown at all.
    static func folded(_ text: String) -> (shown: String, hiddenLines: Int)? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // (Perf) One pass for what splitting the whole text gave: its line count and its first lines (a long paste is
        // folded on every redraw of its row). Characters are counted only as far as the limit.
        let lines = lineScan(text)
        guard lines.count > foldedLines + 2
            || text.index(text.startIndex, offsetBy: foldedCharacters + 200 + 1, limitedBy: text.endIndex) != nil else { return nil }
        var shown = lines.head ?? text
        var cutInLine = false
        if shown.count > foldedCharacters {
            let cut = shown.prefix(foldedCharacters)
            let atSpace = cut.lastIndex(where: { $0 == " " || $0 == "\n" }).map { cut[..<$0] } ?? cut
            shown = String(atSpace.count > foldedCharacters / 2 ? atSpace : cut)
            cutInLine = cut.last != "\n"
        }
        shown = shown.trimmingCharacters(in: .whitespacesAndNewlines)
        let shownLines = shown.components(separatedBy: "\n").count
        let hidden = max(0, lines.count - shownLines)
        return (shown + (cutInLine ? "…" : "\n…"), hidden)
    }

    /// `text.components(separatedBy: "\n")`'s count and its first `foldedLines` joined again, in one pass over the
    /// bytes. That split is at every U+000A (in "\r\n" too, and before a combining mark), so the first lines are the
    /// bytes before the `foldedLines`th newline. `head`: nil when the text has fewer lines (it is all of them).
    static func lineScan(_ text: String) -> (count: Int, head: String?) {
        var text = text
        text.makeContiguousUTF8()
        let scanned = text.utf8.withContiguousStorageIfAvailable { bytes -> (count: Int, head: String?) in
            guard let start = bytes.baseAddress, !bytes.isEmpty else { return (1, nil) }
            let base = UnsafeRawPointer(start)
            let end = base + bytes.count
            var at = base
            var newlines = 0
            var head: String?
            while at < end, let hit = memchr(at, 0x0A, at.distance(to: end)) {
                let found = UnsafeRawPointer(hit)
                newlines += 1
                if newlines == foldedLines {
                    head = String(decoding: UnsafeBufferPointer(start: start, count: base.distance(to: found)), as: UTF8.self)
                }
                at = found + 1
            }
            return (newlines + 1, head)
        }
        if let scanned { return scanned }
        let lines = text.components(separatedBy: "\n")
        return (lines.count, lines.count > foldedLines ? lines.prefix(foldedLines).joined(separator: "\n") : nil)
    }
}
