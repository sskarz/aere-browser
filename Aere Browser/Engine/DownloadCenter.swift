//
//  DownloadCenter.swift
//  Aere Browser
//
//  WKDownloadDelegate for every tab: saves into the downloads folder (the user's ~/Downloads, or the
//  isolated test folder), never overwrites an existing file ("name (2).ext"), and keeps an observable list
//  of items for the downloads popover (M5): progress (KVO on WKDownload.progress), cancel, reveal, clear.
//

import AppKit
import CoreServices
import Foundation
import Darwin
import Observation
import UniformTypeIdentifiers
import WebKit

/// (Tidy Downloads) Size, modification date and inode of a file: "the same file as before" for a rename that lands later.
nonisolated struct FileSignature: Equatable, Sendable {
    var size: Int64
    var modified: Date
    var fileNumber: UInt64

    init?(of url: URL) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attributes[.type] as? FileAttributeType) == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.int64Value,
              let modified = attributes[.modificationDate] as? Date,
              let number = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value else { return nil }
        self.size = size
        self.modified = modified
        self.fileNumber = number
    }
}

@MainActor
@Observable
final class DownloadItem: Identifiable {
    enum Status: Equatable {
        case inProgress
        case finished
        case cancelled
        case failed(String)

        var isFailure: Bool { if case .failed = self { true } else { false } }
    }

    let id = UUID()
    let sourceURL: URL?
    /// (M14 Library) When the download started.
    let startedAt = Date()
    /// The profile of the tab that started it: incognito items are listed only in their own incognito window
    /// and are dropped when it closes (the file itself stays where the user saved it).
    let profile: TabProfile?
    /// (AI extras, Tidy Downloads) The title of the page the download started from, read when it was tracked (never
    /// loads or wakes anything). Untrusted text.
    let pageTitle: String?
    var filename = ""
    var destination: URL?
    /// (Tidy Downloads) The name WebKit saved the file under, kept while a tidy name is in place so "Keep Original Name"
    /// can put it back. Memory only: the Downloads list itself isn't saved, so nothing survives a relaunch.
    var originalFilename: String?
    /// (Tidy Downloads) The user picked the file in the "ask where to save" panel: they named it, nothing renames it.
    var askedWhereToSave = false
    /// (Tidy Downloads) The user pressed Open or Show in Finder: the file may be in use elsewhere, so it isn't renamed.
    var wasOpenedOrRevealed = false
    /// (Tidy Downloads) What the file on disk looked like when the download finished.
    var finishedSignature: FileSignature?
    /// (Tidy Downloads) A tidy pass already ran for this item (one try, no matter the outcome).
    var tidyAttempted = false
    var status = Status.inProgress
    /// 0…1, or -1 while the size is unknown.
    var progress: Double = 0

    init(sourceURL: URL?, profile: TabProfile? = nil, pageTitle: String? = nil) {
        self.sourceURL = sourceURL
        self.profile = profile
        self.pageTitle = pageTitle
    }

    var isPrivate: Bool { profile?.isIncognito == true }

    /// The name shown (and used in accessibility ids) before WebKit has picked the destination.
    var displayName: String { filename.isEmpty ? sourceURL?.lastPathComponent ?? "download" : filename }
}

@MainActor
@Observable
final class DownloadCenter: NSObject {
    let directory: URL
    private(set) var items: [DownloadItem] = []
    @ObservationIgnored private var itemsByDownload: [ObjectIdentifier: DownloadItem] = [:]
    @ObservationIgnored private var downloads: [UUID: WKDownload] = [:]
    @ObservationIgnored private var progressObservations: [UUID: NSKeyValueObservation] = [:]
    /// Under tests "Show in Finder" is recorded here instead of switching to Finder.
    @ObservationIgnored var isTesting = false
    @ObservationIgnored private(set) var revealedURLs: [URL] = []
    /// (M14 Library) Under tests "Open" is recorded here instead of launching the file's application.
    @ObservationIgnored private(set) var openedURLs: [URL] = []
    /// (M12b) "Ask where to save each download" (read at each download; set by the app from AereSettings).
    @ObservationIgnored var asksWhereToSave: () -> Bool = { false }
    /// (M12b) Shows the save panel (WebKitTabEngine.presentSavePanel, which tests answer through a hook).
    @ObservationIgnored var savePanelPresenter: ((SavePanelRequest, NSWindow?, @escaping @MainActor (URL?) -> Void) -> Void)?

    init(directory: URL) {
        self.directory = directory
    }

    func track(_ download: WKDownload, sourceURL: URL?, profile: TabProfile? = nil) {
        let item = DownloadItem(sourceURL: sourceURL ?? download.originalRequest?.url, profile: profile,
                                pageTitle: download.webView?.title)
        items.append(item)
        itemsByDownload[ObjectIdentifier(download)] = item
        downloads[item.id] = download
        download.delegate = self
        progressObservations[item.id] = download.progress.observe(\.fractionCompleted, options: [.new]) {
            [weak item] progress, _ in
            let fraction = progress.totalUnitCount > 0 ? progress.fractionCompleted : -1
            Task { @MainActor [weak item] in
                guard let item, item.status == .inProgress, item.progress != fraction else { return }
                item.progress = fraction
            }
        }
    }

    /// Stops an in-progress download and removes its partial file.
    func cancel(_ item: DownloadItem) {
        guard item.status == .inProgress, let download = downloads[item.id] else { return }
        item.status = .cancelled
        finish(item)
        let destination = item.destination
        let replaced = replacedFiles.removeValue(forKey: item.id)
        download.cancel { _ in
            MainActor.assumeIsolated {
                if let destination { Self.removePartialFile(at: destination) }
                // (M12b QA) The file this download was going to replace comes back (#123).
                if let replaced, let destination { Self.restore(replaced, to: destination) }
            }
        }
    }

    /// Removes what an unfinished download left at `url`: a regular file only, never a folder chosen as the
    /// destination (or anything else that isn't the download's own file).
    nonisolated static func removePartialFile(at url: URL, createdSince: Date? = nil) {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .creationDateKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else { return }
        if let createdSince, let created = values.creationDate, created < createdSince.addingTimeInterval(-1) { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Shows a finished file in Finder.
    func reveal(_ item: DownloadItem) {
        guard let destination = item.destination else { return }
        item.wasOpenedOrRevealed = true
        if isTesting {
            revealedURLs.append(destination)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        }
    }

    /// (M14 Library) Opens a finished file with its default application (recorded, not opened, under tests).
    func open(_ item: DownloadItem) {
        guard item.status == .finished, let destination = item.destination else { return }
        item.wasOpenedOrRevealed = true
        if isTesting {
            openedURLs.append(destination)
        } else {
            NSWorkspace.shared.open(destination)
        }
    }

    /// (M14 Library) Takes one download that isn't running off the list (the file stays on disk).
    func remove(_ item: DownloadItem) {
        guard item.status != .inProgress else { return }
        items.removeAll { $0.id == item.id }
    }

    /// Drops every download that isn't running from the list (files stay on disk); `matching` limits it to the
    /// items a window lists.
    func clearInactive(matching: (DownloadItem) -> Bool = { _ in true }) {
        items.removeAll { $0.status != .inProgress && matching($0) }
    }

    /// An incognito window closed: its downloads leave the list. Finished files stay on disk (the user saved
    /// them); running ones are cancelled and their partial files removed, like a closed incognito session in
    /// other browsers.
    func discardItems(ofProfiles profileIDs: Set<UUID>) {
        let leaving = items.filter { $0.profile.map { profileIDs.contains($0.id) } ?? false }
        guard !leaving.isEmpty else { return }
        leaving.forEach(cancel)
        let ids = Set(leaving.map(\.id))
        items.removeAll { ids.contains($0.id) }
    }

    /// (Tidy Downloads) Renames finished downloads when the user switched that on (a no-op otherwise).
    @ObservationIgnored private(set) lazy var tidier = DownloadTidier(center: self)

    /// (Tidy Downloads) Whether `item`'s file is still the one that finished: there, regular, same size, date and inode.
    func fileIsUnchanged(_ item: DownloadItem) -> Bool {
        guard item.status == .finished, let destination = item.destination, let signature = item.finishedSignature else { return false }
        return FileSignature(of: destination) == signature
    }

    /// (Tidy Downloads) Renames the finished file of `item` to `name` (a file name, made safe and unique here) in the same
    /// folder. Atomic and never replaces anything (`RENAME_EXCL`). False, with nothing changed, when the file was
    /// moved, changed or removed, or the name is unusable. `item` shows the new name afterwards; `remembersOriginal`
    /// keeps the old one for "Keep Original Name".
    @discardableResult
    func renameFinished(_ item: DownloadItem, to name: String, remembersOriginal: Bool) -> Bool {
        guard fileIsUnchanged(item), let current = item.destination else { return false }
        let target = Self.uniqueDestination(for: name, in: current.deletingLastPathComponent(), reserved: reservedPaths)
        guard target.lastPathComponent != current.lastPathComponent,
              target.standardizedFileURL.deletingLastPathComponent() == current.standardizedFileURL.deletingLastPathComponent() else { return false }
        let renamed = current.path.withCString { from in
            target.path.withCString { to in renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 }
        }
        guard renamed else { return false }
        if remembersOriginal { item.originalFilename = item.originalFilename ?? current.lastPathComponent }
        item.destination = target
        item.filename = target.lastPathComponent
        item.finishedSignature = FileSignature(of: target)
        return true
    }

    /// (Tidy Downloads) "Keep Original Name": puts the name WebKit saved the file under back (a numbered name if that one
    /// is taken now), under the same checks as the rename. The item no longer offers the action afterwards.
    @discardableResult
    func restoreOriginalName(_ item: DownloadItem) -> Bool {
        guard let original = item.originalFilename, renameFinished(item, to: original, remembersOriginal: false) else {
            return false
        }
        item.originalFilename = nil
        return true
    }

    private func finish(_ item: DownloadItem) {
        if let destination = item.destination { reservedPaths.remove(destination.standardizedFileURL.path) }
        progressObservations[item.id]?.invalidate()
        progressObservations[item.id] = nil
        downloads[item.id] = nil
    }

    /// (M12b QA) Files a running "ask where to save" download will replace, moved aside until it finishes: item id →
    /// the set-aside copy (in a temporary folder on the same volume). Put back if the download fails or is
    /// cancelled, deleted when it finishes (#123).
    @ObservationIgnored private var replacedFiles: [UUID: URL] = [:]

    /// Moves `url` into a fresh temporary folder on its volume; the moved file's URL, or nil if it couldn't move.
    nonisolated static func setAside(_ url: URL) -> URL? {
        guard let folder = try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                        appropriateFor: url, create: true) else { return nil }
        let copy = folder.appendingPathComponent(url.lastPathComponent, isDirectory: false)
        do {
            try FileManager.default.moveItem(at: url, to: copy)
            return copy
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
    }

    /// Puts a set-aside file back at `destination` (removing a partial download there first).
    nonisolated static func restore(_ copy: URL, to destination: URL) {
        try? FileManager.default.removeItem(at: destination)
        try? FileManager.default.moveItem(at: copy, to: destination)
        try? FileManager.default.removeItem(at: copy.deletingLastPathComponent())
    }

    /// Destinations handed to downloads that haven't finished yet. A file only appears on disk once WebKit
    /// starts writing, so two downloads of the same name started together would otherwise both get "name.ext".
    @ObservationIgnored private var reservedPaths: Set<String> = []

    /// The longest file name APFS accepts, in UTF-8 bytes.
    nonisolated static let maxFilenameBytes = 255

    /// A server-suggested name made safe to create inside the downloads folder:
    /// - path separators (`/`, `\`, `:`) become `-`, so a name can't climb out of the folder;
    /// - control characters (NUL, newlines, tabs…) and bidirectional overrides/isolates are dropped, so a
    ///   name can't hide its real extension ("invoice\u{202E}fdp.exe");
    /// - leading dots and spaces are dropped (no hidden files, no `.`/`..`), trailing dots and spaces too;
    /// - nothing left → "download";
    /// - longer than 255 UTF-8 bytes → the base is shortened, keeping a short extension.
    nonisolated static func sanitizedFilename(_ suggested: String) -> String {
        let bidiControls: Set<UInt32> = [0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
                                         0x2066, 0x2067, 0x2068, 0x2069, 0x061C, 0xFEFF]
        var scalars = String.UnicodeScalarView()
        for scalar in suggested.unicodeScalars {
            if scalar == "/" || scalar == "\\" || scalar == ":" {
                scalars.append("-")
            } else if scalar.properties.generalCategory == .control || bidiControls.contains(scalar.value)
                        || scalar.properties.generalCategory == .lineSeparator
                        || scalar.properties.generalCategory == .paragraphSeparator {
                continue
            } else {
                scalars.append(scalar)
            }
        }
        var name = String(scalars)
        while let first = name.first, first == "." || first.isWhitespace { name.removeFirst() }
        while let last = name.last, last == "." || last.isWhitespace { name.removeLast() }
        if name.isEmpty { name = "download" }
        if name.utf8.count > maxFilenameBytes {
            var ext = (name as NSString).pathExtension
            if ext.utf8.count > 16 { ext = "" }
            var base = ext.isEmpty ? name : (name as NSString).deletingPathExtension
            let budget = maxFilenameBytes - (ext.isEmpty ? 0 : ext.utf8.count + 1) - 12  // room for " (99)"
            while base.utf8.count > budget { base.removeLast() }
            name = ext.isEmpty ? base : "\(base).\(ext)"
        }
        return name
    }

    /// The name a download is saved under: WebKit's suggestion, with two fixes. A `data:` or `blob:` file (a Google
    /// Images thumbnail, a page-made export) has no name of its own and WebKit calls it "Unknown": it becomes "image"
    /// (or "download"). A name without an extension gets the one its type has ("photo" served as image/jpeg is
    /// "photo.jpeg"), so Finder and Quick Look open it.
    nonisolated static func filename(suggested: String, response: URLResponse, requestURL: URL?) -> String {
        var name = suggested.trimmingCharacters(in: .whitespacesAndNewlines)
        let mime = response.mimeType?.lowercased()
        let scheme = (requestURL ?? response.url)?.scheme?.lowercased() ?? ""
        let base = (name as NSString).deletingPathExtension.lowercased()
        if ["data", "blob"].contains(scheme), ["", "unknown", "download", "untitled"].contains(base) {
            let ext = (name as NSString).pathExtension
            name = mime?.hasPrefix("image/") == true ? "image" : "download"
            if !ext.isEmpty { name += ".\(ext)" }
        }
        if (name as NSString).pathExtension.isEmpty, let mime, mime != "application/octet-stream",
           let ext = UTType(mimeType: mime)?.preferredFilenameExtension {
            name += ".\(ext)"
        }
        return name.isEmpty ? "download" : name
    }

    /// `directory/filename`, or `filename (2).ext`, `(3)`… if that name is taken on disk or by a download in
    /// progress. The name is sanitized first (`sanitizedFilename`), and the result is checked to be a direct
    /// child of `directory`.
    nonisolated static func uniqueDestination(for suggested: String, in directory: URL,
                                              reserved: Set<String> = []) -> URL {
        let name = sanitizedFilename(suggested)
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = directory.appendingPathComponent(name, isDirectory: false)
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) || reserved.contains(candidate.standardizedFileURL.path) {
            let numbered = ext.isEmpty ? "\(base) (\(counter))" : "\(base) (\(counter)).\(ext)"
            candidate = directory.appendingPathComponent(numbered, isDirectory: false)
            counter += 1
        }
        // Belt and braces: whatever the name, the file is a direct child of the downloads folder.
        if candidate.standardizedFileURL.deletingLastPathComponent().path != directory.standardizedFileURL.path {
            candidate = directory.appendingPathComponent("download-\(UUID().uuidString.prefix(8))", isDirectory: false)
        }
        return candidate
    }
}

extension DownloadCenter {
    /// (Security audit 2026-12-12, EN-4) Aere isn't sandboxed and doesn't set `LSFileQuarantineEnabled`, so nothing
    /// else is sure to put the `com.apple.quarantine` mark on what it downloads; without it Gatekeeper never checks a
    /// downloaded app, and Open (or a double click in Finder) runs a downloaded `.command`, `.terminal` or script at once.
    /// A file that already carries a mark (WebKit's, or the user's save into a folder that adds one) is left alone. An
    /// incognito download names no addresses: the mark (and the system's quarantine event log) would keep them on disk.
    nonisolated static func applyQuarantine(to file: URL, sourceURL: URL?, pageURL: URL?, isPrivate: Bool) {
        var file = file
        if let existing = try? file.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties,
           !existing.isEmpty { return }
        func webAddress(_ url: URL?) -> URL? {
            guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            return URLDisplay.withoutCredentials(url)
        }
        var properties: [String: Any] = [
            kLSQuarantineAgentNameKey as String: (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? "Aere Browser",
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String,
        ]
        if !isPrivate {
            if let source = webAddress(sourceURL) { properties[kLSQuarantineDataURLKey as String] = source }
            if let page = webAddress(pageURL) { properties[kLSQuarantineOriginURLKey as String] = page }
        }
        var values = URLResourceValues()
        values.quarantineProperties = properties
        try? file.setResourceValues(values)
    }
}

extension DownloadCenter: WKDownloadDelegate {
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping @MainActor (URL?) -> Void) {
        let suggestedFilename = Self.filename(suggested: suggestedFilename, response: response,
                                              requestURL: download.originalRequest?.url)
        if asksWhereToSave(), let savePanelPresenter {
            askForDestination(download, suggestedFilename: suggestedFilename, presenter: savePanelPresenter,
                              completionHandler: completionHandler)
            return
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = Self.uniqueDestination(for: suggestedFilename, in: directory, reserved: reservedPaths)
        reservedPaths.insert(destination.standardizedFileURL.path)
        if let item = itemsByDownload[ObjectIdentifier(download)] {
            item.filename = destination.lastPathComponent
            item.destination = destination
        }
        completionHandler(destination)
    }

    /// (M12b) "Ask where to save each download": the save panel picks the file. Cancelling it cancels the
    /// download before any byte is written and drops it from the list (like Safari: nothing to show). A file the
    /// user chose to replace is moved aside first (WebKit refuses an existing destination) and only deleted once the
    /// download finishes; a failed or cancelled download puts it back (#123). A path another running download
    /// already holds, or a folder, gets a numbered name instead (a download never replaces a folder).
    private func askForDestination(_ download: WKDownload, suggestedFilename: String,
                                   presenter: (SavePanelRequest, NSWindow?, @escaping @MainActor (URL?) -> Void) -> Void,
                                   completionHandler: @escaping @MainActor (URL?) -> Void) {
        let request = SavePanelRequest(purpose: .download, suggestedFilename: Self.sanitizedFilename(suggestedFilename),
                                       allowedContentTypes: [], directory: directory, title: "Save Download")
        let window = download.webView?.window ?? NSApp.keyWindow
        presenter(request, window) { [weak self] chosen in
            guard let self else { return completionHandler(nil) }
            let item = self.itemsByDownload[ObjectIdentifier(download)]
            guard let chosen, chosen.isFileURL, (item?.status ?? .inProgress) == .inProgress else {
                // Cancelled in the panel: no file, no row. (Cancelled from the list meanwhile: its row stays.)
                if let item, item.status == .inProgress {
                    item.status = .cancelled
                    self.finish(item)
                    self.items.removeAll { $0.id == item.id }
                }
                self.itemsByDownload[ObjectIdentifier(download)] = nil
                completionHandler(nil)
                return
            }
            var destination = chosen.standardizedFileURL
            var isFolder: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: destination.path, isDirectory: &isFolder)
            var replaced: URL?
            if exists, !isFolder.boolValue, !self.reservedPaths.contains(destination.path), item != nil {
                replaced = Self.setAside(destination)
            }
            if self.reservedPaths.contains(destination.path) || (exists && replaced == nil) {
                destination = Self.uniqueDestination(for: destination.lastPathComponent,
                                                     in: destination.deletingLastPathComponent(), reserved: self.reservedPaths)
            }
            if let item, let replaced { self.replacedFiles[item.id] = replaced }
            self.reservedPaths.insert(destination.standardizedFileURL.path)
            if let item {
                item.filename = destination.lastPathComponent
                item.destination = destination
                item.askedWhereToSave = true
            }
            completionHandler(destination)
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        if let item = itemsByDownload[ObjectIdentifier(download)], item.status == .inProgress {
            item.status = .finished
            item.progress = 1
            finish(item)
            // (M12b QA) Replaced for real now: drop the set-aside copy of the old file (#123).
            if let replaced = replacedFiles.removeValue(forKey: item.id) {
                try? FileManager.default.removeItem(at: replaced.deletingLastPathComponent())
            }
            // (Security audit 2026-12-12, EN-4) Marked as downloaded from the web before anything can open it.
            if let destination = item.destination {
                Self.applyQuarantine(to: destination, sourceURL: item.sourceURL, pageURL: download.webView?.url,
                                     isPrivate: item.isPrivate)
            }
            // (Tidy Downloads) The file is complete and closed: remember what it looks like, then maybe tidy its name.
            item.finishedSignature = item.destination.flatMap(FileSignature.init(of:))
            tidier.consider(item)
        }
        itemsByDownload[ObjectIdentifier(download)] = nil
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if let item = itemsByDownload[ObjectIdentifier(download)], item.status == .inProgress {
            item.status = .failed(error.localizedDescription)
            finish(item)
            // (M12b QA) WebKit leaves the partial file at the destination; the file it was replacing comes back.
            if let replaced = replacedFiles.removeValue(forKey: item.id), let destination = item.destination {
                Self.restore(replaced, to: destination)
            } else if let destination = item.destination {
                // (Play-test 2026-12-13) Otherwise the cut-off file stayed under its real name, looking complete.
                // Only a file made since this download started: never someone else's file at that path.
                Self.removePartialFile(at: destination, createdSince: item.startedAt)
            }
        }
        itemsByDownload[ObjectIdentifier(download)] = nil
    }
}
