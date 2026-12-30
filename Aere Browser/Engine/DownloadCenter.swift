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
import os

/// (Tidy Downloads) Size, modification date and inode of a file: "the same file as before" for a rename that lands later.
nonisolated struct FileSignature: Equatable, Sendable, Codable {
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
        /// (Decisions 2026-12-13) Stopped by Pause: the bytes so far are kept (`partialFile` + `resumeData`) when the
        /// server allows it; Resume carries on, or starts again from the beginning when it can't.
        case paused

        var isFailure: Bool { if case .failed = self { true } else { false } }
        /// Running or paused: it still has a future (Clear and Remove leave it alone).
        var isActive: Bool { self == .inProgress || self == .paused }
    }

    let id: UUID
    let sourceURL: URL?
    /// (M14 Library) When the download started.
    let startedAt: Date
    /// The profile of the tab that started it: incognito items are listed only in their own incognito window
    /// and are dropped when it closes (the file itself stays where the user saved it).
    let profile: TabProfile?
    /// (AI extras, Tidy Downloads) The title of the page the download started from, read when it was tracked (never
    /// loads or wakes anything). Untrusted text.
    let pageTitle: String?
    /// (SEC-W3) The page the download started on (the tab's committed address then), for the quarantine origin. Read
    /// when it was tracked, never when it finishes: a page can navigate away meanwhile to look like another site.
    var pageURL: URL?
    var filename = ""
    var destination: URL?
    /// (Tidy Downloads) The name WebKit saved the file under, kept while a tidy name is in place so "Keep Original Name"
    /// can put it back.
    var originalFilename: String?
    /// (Tidy Downloads) The user picked the file in the "ask where to save" panel: they named it, nothing renames it.
    var askedWhereToSave = false
    /// (Basics) Save Page As… on a PDF: the save panel comes whatever the setting says, and an error page isn't the file.
    @ObservationIgnored var isSavedPage = false
    /// (Basics 2) What asked for it, while that is there (`isPlacing`).
    @ObservationIgnored weak var page: WKWebView?
    /// (Tidy Downloads) The user pressed Open or Show in Finder: the file may be in use elsewhere, so it isn't renamed.
    var wasOpenedOrRevealed = false
    /// (Tidy Downloads) What the file on disk looked like when the download finished.
    var finishedSignature: FileSignature?
    /// (Tidy Downloads) A tidy pass already ran for this item (one try, no matter the outcome).
    var tidyAttempted = false
    var status = Status.inProgress
    /// (Managing things) It finished before this launch: nothing announces it again.
    var isFromEarlier = false
    /// 0…1, or -1 while the size is unknown.
    var progress: Double = 0
    /// (Decisions 2026-12-13) The address to ask again for Try Again / a Resume that can't carry on: the download's own
    /// GET request (nil for a POST, a `blob:` or `data:` file: those can't be asked for again, so they offer neither).
    var restartURL: URL?
    /// (Decisions 2026-12-13) WebKit's resume data, kept while paused (or after a failure that produced some).
    @ObservationIgnored var resumeData: Data?
    /// (Decisions 2026-12-13) Where the bytes so far wait while paused / failed: a hidden file next to `destination`
    /// (`.<name>.<id>.partial`), never under the real name, so nothing incomplete looks like the finished file.
    @ObservationIgnored var partialFile: URL?
    /// (Decisions 2026-12-13) The user chose to replace an existing file in the save panel: a restart replaces it again.
    @ObservationIgnored var replacesExisting = false
    /// (Decisions 2026-12-13) A restart in flight: the folder and name the new download is saved under (no save panel).
    @ObservationIgnored var restartTarget: URL?
    /// (Decisions 2026-12-13) The file's ETag (or Last-Modified) from the server, for asking for the rest only if the file
    /// is unchanged (`If-Range`). Nil: the server gave none (or a weak ETag), so the bytes so far can't be trusted.
    @ObservationIgnored var validator: String?
    /// (Decisions 2026-12-13) A carried-on download: the bytes kept when it was asked for (the `Range` start), where the
    /// rest is being written (a hidden file, added to `partialFile` when it ends), and the share of the file kept.
    @ObservationIgnored var continuesFrom: Int64?
    @ObservationIgnored var restFile: URL?
    @ObservationIgnored var progressBase: Double = 0
    /// (Decisions 2026-12-13) The running download came from `resumeDownload`: its own resume data is not used (#1802).
    @ObservationIgnored var resumedByWebKit = false

    init(sourceURL: URL?, profile: TabProfile? = nil, pageTitle: String? = nil, id: UUID = UUID(), startedAt: Date = Date()) {
        self.sourceURL = sourceURL
        self.profile = profile
        self.pageTitle = pageTitle
        self.id = id
        self.startedAt = startedAt
    }

    /// (Decisions 2026-12-13) "Paused — 42 %" (the bytes so far are kept), or "Paused" when there is no size to show.
    var pausedText: String { progress > 0 ? "Paused — \(Int((progress * 100).rounded())) %" : "Paused" }

    /// (Decisions 2026-12-13) Pause is offered for a running download that has its file and can be asked for again.
    var canPause: Bool { status == .inProgress && destination != nil && restartURL != nil && profile != nil }
    /// (Decisions 2026-12-13) Try Again: a failed download that can be asked for again (or carried on from its bytes).
    var canRetry: Bool { status.isFailure && restartURL != nil && profile != nil }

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
    /// (2026-12-14 Library drawer) Under tests "Open folder" is counted here instead of opening Finder.
    @ObservationIgnored private(set) var folderOpenCount = 0
    /// (M12b) "Ask where to save each download" (read at each download; set by the app from AereSettings).
    @ObservationIgnored var asksWhereToSave: () -> Bool = { false }
    /// (M12b) Shows the save panel (WebKitTabEngine.presentSavePanel, which tests answer through a hook).
    @ObservationIgnored var savePanelPresenter: ((SavePanelRequest, NSWindow?, @escaping @MainActor (URL?) -> Void) -> Void)?
    /// (Decisions 2026-12-13) A web view in the profile's website data store, to start a download again (Try Again) or
    /// carry one on (Resume) with that profile's cookies. Set by the engine.
    @ObservationIgnored var webViewProvider: ((TabProfile?) -> WKWebView?)?
    private static let log = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "downloads")
    /// The saved lists that are there but couldn't be read: not written until they are (`readUnreadLists`).
    @ObservationIgnored private var unreadLists: Set<URL> = []
    /// Those of them that were read, are damaged, and couldn't be copied.
    @ObservationIgnored private var uncopiedLists: Set<URL> = []
    @ObservationIgnored private var profileLookup: ((UUID) -> TabProfile?)?
    /// (Decisions 2026-12-13) Where paused downloads are saved for the next launch (nil: not saved; tests of the model).
    @ObservationIgnored var pausedStoreURL: URL?
    /// (Managing things) Where the list of finished downloads is saved (nil: not saved).
    @ObservationIgnored var finishedStoreURL: URL?
    /// (Managing things) Off the list, with an Undo still offered (`takeOff`).
    private struct TakenOff {
        var item: DownloadItem
        /// Its file goes to the Trash when the Undo is over. Until then it is saved with the list: after a crash it is listed.
        var isTrashing: Bool
        /// The list was cleared meanwhile: it can't be listed again, whatever becomes of the file.
        var isForgotten = false
    }
    @ObservationIgnored private var takenOff: [UUID: TakenOff] = [:]
    /// Tests: a file goes to the Trash here instead.
    @ObservationIgnored var moveToTrash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    /// Pauses and failures whose bytes are still being put aside, and the Resume / Try Again presses that came meanwhile.
    @ObservationIgnored private var settling: Set<UUID> = [] { didSet { tellIfQuiet() } }
    /// (Basics) Cancelled downloads whose partial file WebKit still holds, and files being written here (`write`).
    @ObservationIgnored private var closing: Set<UUID> = [] { didSet { tellIfQuiet() } }
    /// (Basics) The quit that waits for the running downloads (`stopForQuit`).
    @ObservationIgnored private var whenQuiet: (@MainActor () -> Void)?
    /// (Review 2026-12-13) Carried-on downloads whose rest is being added to the kept bytes: a Pause that lands meanwhile
    /// leaves them alone (the file is complete).
    @ObservationIgnored private var assembling: Set<UUID> = []
    @ObservationIgnored private var restartAfterSettling: Set<UUID> = []

    init(directory: URL) {
        self.directory = directory
    }

    /// `pageURL`: the page the download started on (SEC-W3), the committed address, never `webView.url` (which may
    /// already be a pending navigation's).
    func track(_ download: WKDownload, sourceURL: URL?, profile: TabProfile? = nil, pageURL: URL? = nil) {
        let item = DownloadItem(sourceURL: sourceURL ?? download.originalRequest?.url, profile: profile,
                                pageTitle: download.webView?.title)
        item.pageURL = pageURL
        item.page = download.webView
        item.restartURL = Self.restartURL(of: download.originalRequest)
        list(item)
        attach(download, to: item)
    }

    /// (Basics) Saves the file a tab shows (a PDF), from the cache where it is still there.
    func savePage(_ url: URL, in webView: WKWebView, profile: TabProfile?) {
        webView.startDownload(using: URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad)) { [weak self] download in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.track(download, sourceURL: url, profile: profile, pageURL: url)
                self.itemsByDownload[ObjectIdentifier(download)]?.isSavedPage = true
            }
        }
    }

    /// (Tests list one that no page started.)
    func list(_ item: DownloadItem) { items.append(item) }

    /// (Basics 2) A download of `page` has no place yet: the save panel may be up, over its window.
    func isPlacing(from page: WKWebView?) -> Bool {
        items.contains { $0.status == .inProgress && $0.destination == nil && $0.page != nil && $0.page === page }
    }

    /// (Decisions 2026-12-13) The address a download can be asked for again: a plain GET over http(s) only (a form's POST
    /// would be sent twice; `blob:` / `data:` files live only in their page).
    nonisolated static func restartURL(of request: URLRequest?) -> URL? {
        guard let request, let url = request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              (request.httpMethod ?? "GET").uppercased() == "GET", request.httpBody == nil else { return nil }
        return url
    }

    /// Follows `download` for `item`: its delegate, its progress, and the maps the delegate callbacks read.
    private func attach(_ download: WKDownload, to item: DownloadItem) {
        itemsByDownload[ObjectIdentifier(download)] = item
        downloads[item.id] = download
        download.delegate = self
        progressObservations[item.id]?.invalidate()
        progressObservations[item.id] = download.progress.observe(\.fractionCompleted, options: [.new]) {
            [weak item] progress, _ in
            let fraction = progress.totalUnitCount > 0 ? progress.fractionCompleted : -1
            Task { @MainActor [weak item] in
                guard let item, item.status == .inProgress else { return }
                // A carried-on download (Decisions 2026-12-13) reports the rest only: the bytes kept come first.
                let shown = fraction < 0 ? fraction : item.progressBase + fraction * (1 - item.progressBase)
                // A resumed download reports nothing known for a moment: keep the bytes so far on screen meanwhile.
                if shown < 0, item.progress > 0, item.destination != nil { return }
                if item.progress != shown { item.progress = shown }
            }
        }
    }

    /// Stops an in-progress download and removes its partial file. (Decisions 2026-12-13) A paused one is cancelled
    /// too: its kept bytes go.
    func cancel(_ item: DownloadItem) {
        if item.status == .paused {
            item.status = .cancelled
            // A pause still settling cleans up when it lands (`settle` sees the cancel).
            if !settling.contains(item.id) { forgetPausedBytes(item) }
            if let destination = item.destination { reservedPaths.remove(destination.standardizedFileURL.path) }
            savePausedDownloads()
            return
        }
        guard item.status == .inProgress else { return }
        item.status = .cancelled
        let rest = item.restFile
        item.restFile = nil
        item.continuesFrom = nil
        guard let download = downloads[item.id] else {
            // A restart still waiting for WebKit's download object: `attach` never comes for a cancelled item.
            finish(item)
            forgetPausedBytes(item)
            return
        }
        finish(item)
        let destination = rest == nil ? item.destination : nil
        let replaced = replacedFiles.removeValue(forKey: item.id)
        closing.insert(item.id)
        download.cancel { [weak self] _ in
            MainActor.assumeIsolated {
                defer { self?.closing.remove(item.id) }
                if let destination { Self.removePartialFile(at: destination) }
                if let rest { Self.removePartialFile(at: rest) }
                self?.forgetPausedBytes(item)
                // (M12b QA) The file this download was going to replace comes back (#123).
                if let replaced, let destination = item.destination { Self.restore(replaced, to: destination) }
            }
        }
    }

    // MARK: Pause, Resume, Try Again (Decisions 2026-12-13)

    /// Pauses a running download: WebKit stops it and hands back resume data; the bytes so far move to a hidden file next
    /// to the destination (never left under the real name). A server that gives no resume data and no validator
    /// (ETag / Last-Modified) leaves nothing to keep: the partial file goes and Resume starts again from the beginning
    /// (quietly: the row just says "Paused").
    func pause(_ item: DownloadItem) {
        guard item.canPause, let download = downloads[item.id] else { return }
        item.status = .paused
        settling.insert(item.id)
        detach(item)
        let key = ObjectIdentifier(download)
        download.cancel { [weak self] data in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Kept until now: a download that finished just as Pause was pressed still lands (`downloadDidFinish`).
                self.itemsByDownload[key] = nil
                Task { @MainActor in await self.settle(item, resumeData: data) }
            }
        }
    }

    /// (Basics) Aere quits: WebKit would leave what the running downloads wrote so far under the files' real names. They are
    /// paused instead and wait in the list for the next launch; one that can't be asked for again, or of a private window, is
    /// cancelled. False with nothing to wait for, else `done` comes once the files are put away, or after `limit`.
    func stopForQuit(within limit: Duration = .seconds(3), done: @escaping @MainActor () -> Void) -> Bool {
        restartAfterSettling.removeAll()
        for item in items where item.status == .inProgress && !assembling.contains(item.id) && !closing.contains(item.id) {
            if downloads[item.id] == nil, item.restartTarget != nil || item.resumedByWebKit {
                takeBackRestart(item)
            } else if item.canPause, !item.isPrivate {
                pause(item)
            } else {
                cancel(item)
            }
        }
        guard !settling.isEmpty || !closing.isEmpty else { return false }
        whenQuiet = done
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: limit)
            self?.endQuitWait()
        }
        return true
    }

    /// Resume or Try Again was just pressed and WebKit hasn't handed over its download yet: paused again, with the bytes kept
    /// before. `attachRestarted` stops the download that still comes.
    private func takeBackRestart(_ item: DownloadItem) {
        item.status = .paused
        item.continuesFrom = nil
        if item.resumedByWebKit {
            item.resumedByWebKit = false
            guard let destination = item.destination else { return }
            // `placeBack` had put them under the real name already.
            item.partialFile = Self.movePartialAside(destination, id: item.id, createdSince: item.startedAt)
            if let replaced = replacedFiles.removeValue(forKey: item.id) {
                Self.restore(replaced, to: destination)
                item.replacesExisting = true
            }
        }
        savePausedDownloads()
    }

    private func tellIfQuiet() {
        guard whenQuiet != nil, settling.isEmpty, closing.isEmpty else { return }
        // (After the change that emptied them is through: the paused list is saved right after it.)
        Task { @MainActor [weak self] in
            guard let self, self.settling.isEmpty, self.closing.isEmpty else { return }
            self.endQuitWait()
        }
    }

    private func endQuitWait() {
        let done = whenQuiet
        whenQuiet = nil
        done?()
    }

    /// After a download stopped (Pause, or a failure): what it wrote goes where a later Resume / Try Again can use it,
    /// never under the real name; then any Resume / Try Again pressed meanwhile runs.
    private func settle(_ item: DownloadItem, resumeData: Data?) async {
        // It finished just as it was paused and its parts are being joined: that finish owns the item.
        if assembling.contains(item.id) { return }
        if item.status != .finished {
            let keep = item.status == .paused || item.status.isFailure
            await keepStoppedBytes(item, resumeData: resumeData, keep: keep && item.restartURL != nil)
            // (M12b QA) The file a "replace" in the save panel set aside comes back while the download is stopped.
            if let replaced = replacedFiles.removeValue(forKey: item.id), let destination = item.destination {
                Self.restore(replaced, to: destination)
                item.replacesExisting = true
            }
            if item.status != .paused, let destination = item.destination {
                reservedPaths.remove(destination.standardizedFileURL.path)
            }
            // Taken off the list while it settled (Remove / Clear / a private window closing): nothing can use the bytes.
            // With its Undo still offered they wait for that.
            if !keep || (takenOff[item.id] == nil && !items.contains { $0 === item }) { forgetPausedBytes(item) }
        }
        settling.remove(item.id)
        savePausedDownloads()
        if restartAfterSettling.remove(item.id) != nil, item.status == .paused || item.status.isFailure { restart(item) }
    }

    /// Moves the stopped download's bytes to the hidden partial file (or, for a carried-on download, adds the rest it got
    /// to it). Resume data is kept only from a download WebKit started itself: (#1802) the resume data of a download that
    /// was already resumed counts the first part twice, and carrying on from it leaves a hole in the file.
    private func keepStoppedBytes(_ item: DownloadItem, resumeData: Data?, keep: Bool) async {
        let trusted = item.resumedByWebKit ? nil : resumeData
        item.resumedByWebKit = false
        item.progressBase = 0
        if let rest = item.restFile {
            item.restFile = nil
            item.continuesFrom = nil
            item.resumeData = nil
            await Self.waitForStableSize(of: rest)
            if keep, let partial = item.partialFile {
                let added = await Task.detached { Self.append(rest, to: partial) }.value
                if !added { forgetPausedBytes(item) }
            }
            Self.removePartialFile(at: rest)
            return
        }
        if item.restartTarget != nil {
            // (Review 2026-12-13) Stopped before the server answered the Resume / Try Again: nothing was written yet, so
            // the kept bytes (and their validator) stay as they were.
            item.restartTarget = nil
            item.continuesFrom = nil
            if !keep { forgetPausedBytes(item) }
            return
        }
        guard let destination = item.destination else { return }
        // (#1802) The network process may still be writing the last bytes it received when the cancel returns: the file
        // is moved only once its size has stopped changing.
        await Self.waitForStableSize(of: destination)
        if keep, trusted != nil || item.validator != nil,
           let kept = Self.movePartialAside(destination, id: item.id, createdSince: item.startedAt) {
            item.partialFile = kept
            item.resumeData = trusted
        } else {
            Self.removePartialFile(at: destination, createdSince: item.startedAt)
            forgetPausedBytes(item)
        }
    }

    /// Waits until `url`'s size has been the same for three samples 100 ms apart (at most about 3 s).
    nonisolated static func waitForStableSize(of url: URL) async {
        var last: Int64 = -2
        var steady = 0
        for _ in 0..<30 {
            let size = fileSize(url) ?? -1
            steady = size == last ? steady + 1 : 0
            if steady >= 2 { return }
            last = size
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    nonisolated static func fileSize(_ url: URL) -> Int64? {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value
    }

    /// Adds `rest` to the end of `partial` (1 MB at a time) and deletes `rest`. False if either can't be opened or written.
    nonisolated static func append(_ rest: URL, to partial: URL) -> Bool {
        guard isRegularFile(rest), isRegularFile(partial), let input = try? FileHandle(forReadingFrom: rest),
              let output = try? FileHandle(forWritingTo: partial) else { return false }
        defer {
            try? input.close()
            try? output.close()
        }
        do {
            try output.seekToEnd()
            while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty { try output.write(contentsOf: chunk) }
        } catch {
            return false
        }
        try? FileManager.default.removeItem(at: rest)
        return true
    }

    /// Carries on a paused download (from its kept bytes when there are any, else from the beginning).
    func resume(_ item: DownloadItem) {
        guard item.status == .paused else { return }
        if settling.contains(item.id) {
            restartAfterSettling.insert(item.id)
            return
        }
        restart(item)
    }

    /// Try Again on a failed download: from the bytes the failure kept, else the address again, in the same profile,
    /// into the same folder under the same name rules.
    func retry(_ item: DownloadItem) {
        guard item.canRetry else { return }
        if settling.contains(item.id) {
            restartAfterSettling.insert(item.id)
            return
        }
        restart(item)
    }

    /// The shared path of Resume and Try Again: WebKit's resume data when it is trustworthy and the server gave no
    /// validator; else the rest of the file
    /// asked for with a byte range that only applies if the file is unchanged (`If-Range`); else the whole file again.
    private func restart(_ item: DownloadItem) {
        guard let url = item.restartURL, let webView = webViewProvider?(item.profile) else {
            AereSound.beep()
            return
        }
        let wasFailure = item.status.isFailure
        item.status = .inProgress
        item.progressBase = 0
        // This item's own hold on its name (kept while paused) must not block putting its bytes back.
        if let destination = item.destination { reservedPaths.remove(destination.standardizedFileURL.path) }
        if wasFailure { item.finishedSignature = nil }
        // (Review 2026-12-13, #1803) WebKit's own resume is used only when the server gave no ETag / Last-Modified: it never
        // shows Aere the server's answer, so an expired link's 404 page would be saved as the finished file. With a
        // validator Aere asks for the rest itself (below) and sees every answer.
        if item.validator == nil, let data = item.resumeData, let partial = item.partialFile, let destination = item.destination,
           Self.resumeData(data, names: destination), Self.isRegularFile(partial), placeBack(partial, at: destination, for: item) {
            item.resumeData = nil
            item.partialFile = nil
            item.resumedByWebKit = true
            reservedPaths.insert(destination.standardizedFileURL.path)
            savePausedDownloads()
            webView.resumeDownload(fromResumeData: data) { [weak self] download in
                MainActor.assumeIsolated { self?.attachRestarted(download, to: item) }
            }
            return
        }
        item.resumeData = nil
        if let destination = item.destination {
            item.restartTarget = destination
            reservedPaths.insert(destination.standardizedFileURL.path)
        }
        var request = URLRequest(url: url)
        if let partial = item.partialFile, Self.isRegularFile(partial), let validator = item.validator,
           let size = Self.fileSize(partial), size > 0 {
            // The rest only: a server that ignores ranges, or a file that changed, answers with the whole file instead.
            item.continuesFrom = size
            request.setValue("bytes=\(size)-", forHTTPHeaderField: "Range")
            request.setValue(validator, forHTTPHeaderField: "If-Range")
        } else {
            forgetPausedBytes(item)
            item.progress = 0
        }
        savePausedDownloads()
        webView.startDownload(using: request) { [weak self] download in
            MainActor.assumeIsolated { self?.attachRestarted(download, to: item) }
        }
    }

    private func attachRestarted(_ download: WKDownload, to item: DownloadItem) {
        guard item.status == .inProgress, downloads[item.id] == nil else {
            // Cancelled while WebKit was starting it.
            download.cancel { _ in
                MainActor.assumeIsolated {
                    if let destination = item.destination, item.restartTarget == nil {
                        Self.removePartialFile(at: destination, createdSince: item.startedAt)
                    }
                }
            }
            return
        }
        attach(download, to: item)
    }

    /// Moves the kept bytes back under the real name for WebKit to carry on writing there (its resume data names that
    /// path). A file that took the name meanwhile wins: false, and the download carries on another way. A file the save
    /// panel's "replace" put back is set aside again.
    private func placeBack(_ partial: URL, at destination: URL, for item: DownloadItem) -> Bool {
        if FileManager.default.fileExists(atPath: destination.path) || reservedPaths.contains(destination.standardizedFileURL.path) {
            guard item.replacesExisting, !reservedPaths.contains(destination.standardizedFileURL.path),
                  let aside = Self.setAside(destination) else { return false }
            replacedFiles[item.id] = aside
        }
        do {
            try FileManager.default.moveItem(at: partial, to: destination)
            return true
        } catch {
            if let aside = replacedFiles.removeValue(forKey: item.id) { Self.restore(aside, to: destination) }
            return false
        }
    }

    /// (Review 2026-12-13) Gives the complete kept bytes the download's name: a file the save panel's "replace" chose is
    /// set aside again (deleted when it finishes); any other file that took the name meanwhile keeps it and the download
    /// gets a numbered name. Nil only if the move itself fails.
    private func placeAssembled(_ partial: URL, at target: URL, for item: DownloadItem) -> URL? {
        let held = target.standardizedFileURL.path
        reservedPaths.remove(held)
        var destination = target.standardizedFileURL
        if FileManager.default.fileExists(atPath: destination.path) {
            if item.replacesExisting, replacedFiles[item.id] == nil, Self.isRegularFile(destination),
               let aside = Self.setAside(destination) {
                replacedFiles[item.id] = aside
            } else {
                destination = Self.uniqueDestination(for: target.lastPathComponent, in: target.deletingLastPathComponent(),
                                                     reserved: reservedPaths)
            }
        }
        do {
            try FileManager.default.moveItem(at: partial, to: destination)
            reservedPaths.insert(destination.standardizedFileURL.path)
            return destination
        } catch {
            if let aside = replacedFiles.removeValue(forKey: item.id) { Self.restore(aside, to: target) }
            reservedPaths.insert(held)
            return nil
        }
    }

    /// Deletes the kept bytes of a paused or failed download (only the hidden files Aere made).
    private func forgetPausedBytes(_ item: DownloadItem) {
        for file in [item.partialFile, item.restFile].compactMap({ $0 }) where Self.isPartialFileName(file.lastPathComponent, orRest: true) {
            Self.removePartialFile(at: file)
        }
        item.partialFile = nil
        item.restFile = nil
        item.resumeData = nil
        item.continuesFrom = nil
    }

    /// The hidden name the kept bytes wait under: `.<name>.<8 hex>.partial` next to the destination.
    nonisolated static func partialURL(for destination: URL, id: UUID, kind: String? = nil) -> URL {
        let tag = id.uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
        var name = ".\(destination.lastPathComponent).\(tag)\(kind.map { ".\($0)" } ?? "").partial"
        while name.utf8.count > maxFilenameBytes { name.remove(at: name.index(after: name.startIndex)) }
        return destination.deletingLastPathComponent().appendingPathComponent(name, isDirectory: false)
    }

    /// Exactly that. (A long name loses its beginning, never its end.) `orRest`: also the rest of a download carried on.
    nonisolated static func isPartialFileName(_ name: String, orRest: Bool = false) -> Bool {
        // (By bytes: a name may begin with an accent that joins the dot.)
        var rest = Substring(name).utf8
        func drop(_ end: String) -> Bool {
            guard rest.suffix(end.utf8.count).elementsEqual(end.utf8) else { return false }
            rest = rest.dropLast(end.utf8.count)
            return true
        }
        guard drop(".partial") else { return false }
        if orRest { _ = drop(".rest") }
        let tag = rest.suffix(8)
        guard tag.count == 8, tag.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains($0) }) else { return false }
        rest = rest.dropLast(8)
        return rest.first == UInt8(ascii: ".") && rest.last == UInt8(ascii: ".") && rest.count > 1
    }

    nonisolated static func isRegularFile(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }

    /// Moves what a stopped download wrote at `destination` to its hidden partial name; nil if there is no such file (or
    /// it isn't this download's: older than `createdSince`).
    nonisolated static func movePartialAside(_ destination: URL, id: UUID, createdSince: Date) -> URL? {
        guard let values = try? destination.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .creationDateKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
        if let created = values.creationDate, created < createdSince.addingTimeInterval(-1) { return nil }
        let target = partialURL(for: destination, id: id)
        try? FileManager.default.removeItem(at: target)
        do {
            try FileManager.default.moveItem(at: destination, to: target)
            return target
        } catch {
            return nil
        }
    }

    /// The file WebKit's resume data carries on writing (`NSURLSessionResumeInfoLocalPath` of the keyed archive, as
    /// `WKWebView.resumeDownload` reads it). Nil for data it would refuse: resuming that raises, so it is never tried.
    nonisolated static func resumeLocalPath(_ data: Data) -> String? {
        guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        unarchiver.requiresSecureCoding = true
        defer { unarchiver.finishDecoding() }
        let classes: [AnyClass] = [NSDictionary.self, NSArray.self, NSString.self, NSNumber.self, NSData.self, NSURL.self,
                                   NSURLRequest.self, NSDate.self]
        // The literal key WebKit archives under (Foundation's `NSKeyedArchiveRootObjectKey` constant is "root").
        guard let root = unarchiver.decodeObject(of: classes, forKey: "NSKeyedArchiveRootObjectKey") as? NSDictionary else {
            return nil
        }
        return root["NSURLSessionResumeInfoLocalPath"] as? String
    }

    /// Whether `data` carries on writing `destination` (the same folder after resolving links such as /tmp → /private/tmp,
    /// and the same name).
    nonisolated static func resumeData(_ data: Data, names destination: URL) -> Bool {
        guard let path = resumeLocalPath(data) else { return false }
        let named = URL(fileURLWithPath: path, isDirectory: false)
        func folder(_ url: URL) -> String { url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path }
        return named.lastPathComponent == destination.lastPathComponent && folder(named) == folder(destination)
    }

    // MARK: Paused downloads across a relaunch (Decisions 2026-12-13)

    /// One paused download as saved (`Paused Downloads.json` in the app's storage folder, owner-only).
    nonisolated struct PausedRecord: Codable, Equatable, Sendable {
        var id: UUID
        var url: URL
        var sourceURL: URL?
        var filename: String
        var destination: String
        var partial: String?
        var resumeData: Data?
        var progress: Double
        var profileID: UUID
        var startedAt: Date
        var askedWhereToSave: Bool
        var replacesExisting: Bool
        var pageTitle: String?
        var validator: String?
    }

    /// Paused downloads of a normal profile are saved, so Resume works after a relaunch; a private window's never are
    /// (they go with the window, as other browsers do).
    /// False: nothing on disk can name them.
    @discardableResult
    func savePausedDownloads() -> Bool {
        guard let pausedStoreURL else { return false }
        readUnreadLists()
        let records = items.filter { $0.status == .paused && !$0.isPrivate }.compactMap { item -> PausedRecord? in
            guard let url = item.restartURL, let destination = item.destination, let profile = item.profile else { return nil }
            return PausedRecord(id: item.id, url: url, sourceURL: item.sourceURL, filename: item.filename,
                                destination: destination.path, partial: item.partialFile?.path, resumeData: item.resumeData,
                                progress: item.progress, profileID: profile.id, startedAt: item.startedAt,
                                askedWhereToSave: item.askedWhereToSave, replacesExisting: item.replacesExisting,
                                pageTitle: item.pageTitle, validator: item.validator)
        }
        // (Review 2026-12-13) Owner-only: resume data can hold the request.
        return save(records, toList: pausedStoreURL)
    }

    /// At launch: the paused downloads of the last session come back as paused rows. A record whose profile is gone is
    /// dropped with its kept bytes; kept bytes that are missing, or resume data that names another file, mean Resume
    /// starts again from the beginning.
    func restorePausedDownloads(profile: @escaping (UUID) -> TabProfile?) {
        profileLookup = profile
        if let pausedStoreURL { restorePausedDownloads(from: Self.files(ofList: pausedStoreURL), profile: profile) }
    }

    private func restorePausedDownloads(from files: [URL], profile: (UUID) -> TabProfile?) {
        let lists = files.compactMap { readList(PausedRecord.self, at: $0) }
        guard !lists.isEmpty else { return }
        var restored: [DownloadItem] = []
        for record in lists.joined() where !(items + restored).contains(where: { $0.id == record.id }) {
            let destination = URL(fileURLWithPath: record.destination, isDirectory: false)
            // Only a hidden partial Aere named, next to the destination, is ever touched.
            let partial = record.partial.map { URL(fileURLWithPath: $0, isDirectory: false) }.flatMap { url -> URL? in
                url.deletingLastPathComponent().standardizedFileURL == destination.deletingLastPathComponent().standardizedFileURL
                    && Self.isPartialFileName(url.lastPathComponent) ? url : nil
            }
            guard let tabProfile = profile(record.profileID), !tabProfile.isIncognito,
                  ["http", "https"].contains(record.url.scheme?.lowercased() ?? "") else {
                if let partial { Self.removePartialFile(at: partial) }
                continue
            }
            let item = DownloadItem(sourceURL: record.sourceURL, profile: tabProfile, pageTitle: record.pageTitle, id: record.id,
                                    startedAt: record.startedAt)
            item.restartURL = record.url
            item.filename = record.filename
            item.destination = destination
            item.askedWhereToSave = record.askedWhereToSave
            item.replacesExisting = record.replacesExisting
            item.status = .paused
            item.progress = record.progress
            item.validator = record.validator
            if let partial, Self.isRegularFile(partial),
               record.validator != nil || record.resumeData.map({ Self.resumeData($0, names: destination) }) == true {
                item.partialFile = partial
                item.resumeData = record.resumeData.flatMap { Self.resumeData($0, names: destination) ? $0 : nil }
            } else {
                if let partial { Self.removePartialFile(at: partial) }
                item.progress = 0
            }
            reservedPaths.insert(destination.standardizedFileURL.path)
            restored.append(item)
        }
        items.insert(contentsOf: restored.sorted { $0.startedAt < $1.startedAt }, at: 0)
        savePausedDownloads()
    }

    /// At quit: kept bytes of failed downloads (only Try Again in this session could use them) and of private paused
    /// ones are deleted; normal paused ones stay for the next launch.
    func prepareForTermination() {
        // (Review 2026-12-13) A pause or failure still settling (waiting for the file's size to stop changing) is
        // settled now, without waiting: nothing incomplete stays under the real name. A paused one with a validator
        // keeps its bytes (Resume asks for the rest); anything else goes.
        let all = items + takenOff.values.map(\.item)
        for item in all where settling.contains(item.id) && !assembling.contains(item.id) {
            if let rest = item.restFile {
                Self.removePartialFile(at: rest)
                item.restFile = nil
                item.continuesFrom = nil
            } else if item.partialFile == nil, item.restartTarget == nil, let destination = item.destination {
                if item.status == .paused, !item.isPrivate, item.validator != nil,
                   let kept = Self.movePartialAside(destination, id: item.id, createdSince: item.startedAt) {
                    item.partialFile = kept
                } else {
                    Self.removePartialFile(at: destination, createdSince: item.startedAt)
                }
            }
            item.resumeData = nil
            item.restartTarget = nil
            if let replaced = replacedFiles.removeValue(forKey: item.id), let destination = item.destination {
                Self.restore(replaced, to: destination)
                item.replacesExisting = true
            }
        }
        let isSaved = savePausedDownloads()
        for item in all where item.status.isFailure || (item.status == .paused && (item.isPrivate || !isSaved)) {
            forgetPausedBytes(item)
        }
        if !unreadLists.isEmpty { saveFinishedDownloads() }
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

    /// (2026-12-14 Library drawer) "Open folder": the downloads folder in Finder (counted, not opened, under tests).
    func openFolder() {
        if isTesting {
            folderOpenCount += 1
        } else {
            NSWorkspace.shared.open(directory)
        }
    }

    /// (M14 Library) Takes one download that isn't running off the list (the file stays on disk).
    func remove(_ item: DownloadItem) { letGo(Set(takeOff([item]))) }

    // MARK: Off the list, with Undo (Managing things)

    /// Takes the ones that aren't running off the list at once and answers their ids. What they are made of stays until
    /// `letGo`; `putBack` lists them again. `trashing`: their files go to the Trash then, not before. (Aere may not be let
    /// back into the Trash, so a file that is already there couldn't come back.)
    @discardableResult
    func takeOff(_ leaving: [DownloadItem], trashing: Bool = false) -> [UUID] {
        let ids = leaving.filter { item in !item.status.isActive && items.contains { $0 === item } }.map(\.id)
        guard !ids.isEmpty else { return [] }
        for item in items where ids.contains(item.id) {
            takenOff[item.id] = TakenOff(item: item, isTrashing: trashing)
            restartAfterSettling.remove(item.id)
        }
        items.removeAll { ids.contains($0.id) }
        saveFinishedDownloads()
        return ids
    }

    /// Undo. False: none of them may be listed any more (the list was cleared, or their profile went). Their files stay.
    @discardableResult
    func putBack(_ ids: some Sequence<UUID>) -> Bool {
        let back = ids.compactMap { takenOff.removeValue(forKey: $0) }.filter { !$0.isForgotten }.map(\.item)
        guard !back.isEmpty else { return false }
        items = (items + back).sorted { $0.startedAt < $1.startedAt }
        saveFinishedDownloads()
        return true
    }

    /// The Undo is over. A file that should go to the Trash but is another one by now, or that can't be moved, stays and is
    /// listed again (unless the list was cleared); those are answered.
    @discardableResult
    func letGo(_ ids: Set<UUID>) -> [DownloadItem] {
        var kept: [DownloadItem] = []
        for taken in ids.compactMap({ takenOff[$0] }) {
            let item = taken.item
            if taken.isTrashing, let file = item.destination {
                // (The person was quicker. With its folder gone too, its disk may only be away.)
                let isTakenAway = Self.file(of: item) == .gone && FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path)
                guard isTakenAway || fileIsUnchanged(item) && (try? moveToTrash(file)) != nil else {
                    kept.append(item)
                    continue
                }
            }
            forgetPausedBytes(item)
            takenOff[item.id] = nil
        }
        if !putBack(kept.map(\.id)) { saveFinishedDownloads() }
        return kept
    }

    /// Clearing beats Undo: what is off the list with an Undo still offered can't come back to it. A file on its way to the
    /// Trash still goes there, and Undo can still keep it from that.
    private func forgetTakenOff(where matches: (DownloadItem) -> Bool) {
        for (id, taken) in takenOff where matches(taken.item) {
            if taken.isTrashing {
                takenOff[id]?.isForgotten = true
            } else {
                forgetPausedBytes(taken.item)
                takenOff[id] = nil
            }
        }
        saveFinishedDownloads()
    }

    // MARK: Finished downloads across a relaunch (Managing things)

    /// One finished download as saved (`Finished Downloads.json` in the app's storage folder, owner-only).
    nonisolated struct FinishedRecord: Codable, Equatable, Sendable {
        var id: UUID
        var sourceURL: URL?
        var filename: String
        var originalFilename: String?
        var destination: String
        var signature: FileSignature?
        var profileID: UUID
        var startedAt: Date
    }

    /// The newest this many are kept.
    static let mostFinishedKept = 200

    /// The profiles couldn't be read at launch: every saved download would look like one of a profile that is gone. The saved
    /// lists (and the bytes of what is paused) stay as they are for the next launch, and this session adds nothing to them.
    func leaveSavedListsAlone() {
        pausedStoreURL = nil
        finishedStoreURL = nil
    }

    /// Without it the list was empty after every quit, and the files could only be found in Finder. A private window's are
    /// never saved.
    func saveFinishedDownloads() {
        guard let finishedStoreURL else { return }
        readUnreadLists()
        let waiting = takenOff.values.filter { $0.isTrashing && !$0.isForgotten }.map(\.item)
        let listed = waiting.isEmpty ? items : (items + waiting).sorted { $0.startedAt < $1.startedAt }
        let records = listed.filter { $0.status == .finished && !$0.isPrivate }.compactMap { item -> FinishedRecord? in
            guard let destination = item.destination, let profile = item.profile else { return nil }
            // (A `data:` file's address is the whole file.)
            let source = item.sourceURL.flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") && $0.absoluteString.utf8.count <= 4_096 ? $0 : nil }
            return FinishedRecord(id: item.id, sourceURL: source, filename: item.filename, originalFilename: item.originalFilename,
                                  destination: destination.path, signature: item.finishedSignature, profileID: profile.id,
                                  startedAt: item.startedAt)
        }.suffix(Self.mostFinishedKept)
        save(Array(records), toList: finishedStoreURL)
    }

    /// At launch. Those of a profile that is gone are dropped.
    func restoreFinishedDownloads(profile: @escaping (UUID) -> TabProfile?) {
        profileLookup = profile
        if let finishedStoreURL { restoreFinishedDownloads(from: Self.files(ofList: finishedStoreURL), profile: profile) }
    }

    private func restoreFinishedDownloads(from files: [URL], profile: (UUID) -> TabProfile?) {
        let lists = files.compactMap { readList(FinishedRecord.self, at: $0) }
        guard !lists.isEmpty else { return }
        var listed = Set(items.map(\.id))
        let restored = lists.joined().compactMap { record -> DownloadItem? in
            guard listed.insert(record.id).inserted, let tabProfile = profile(record.profileID), !tabProfile.isIncognito else { return nil }
            let item = DownloadItem(sourceURL: record.sourceURL, profile: tabProfile, id: record.id, startedAt: record.startedAt)
            item.filename = record.filename
            item.originalFilename = record.originalFilename
            item.destination = URL(fileURLWithPath: record.destination, isDirectory: false)
            item.finishedSignature = record.signature
            item.tidyAttempted = true
            item.isFromEarlier = true
            item.status = .finished
            item.progress = 1
            return item
        }
        items = (items + restored).sorted { $0.startedAt < $1.startedAt }
        saveFinishedDownloads()
    }

    // MARK: A saved list that can't be read

    /// A list, and the file beside it that takes what is saved while it can't be read. The next time it can be, they are one again.
    private static func files(ofList list: URL) -> [URL] { [list, list.appendingPathExtension("next")] }

    /// False: neither file may be written, or the second couldn't be.
    @discardableResult
    private func save<Record: Encodable>(_ records: [Record], toList list: URL) -> Bool {
        let next = Self.files(ofList: list)[1]
        if unreadLists.contains(list) { return !unreadLists.contains(next) && Self.save(records, to: next) }
        if Self.save(records, to: list), !unreadLists.contains(next) { try? FileManager.default.removeItem(at: next) }
        return true
    }

    /// What couldn't be read before, if it can be now: its downloads are listed, and saved with the others.
    private func readUnreadLists() {
        guard !unreadLists.isEmpty, let profileLookup else { return }
        if let pausedStoreURL { restorePausedDownloads(from: Self.files(ofList: pausedStoreURL).filter(unreadLists.contains), profile: profileLookup) }
        if let finishedStoreURL { restoreFinishedDownloads(from: Self.files(ofList: finishedStoreURL).filter(unreadLists.contains), profile: profileLookup) }
    }

    private func leaveUnread(_ list: URL, isDamaged: Bool) {
        if isDamaged { uncopiedLists.insert(list) } else { uncopiedLists.remove(list) }
        guard unreadLists.insert(list).inserted else { return }
        // (It names files and sites: none of it in the log.)
        Self.log.error("A saved list of downloads \(isDamaged ? "is damaged and no copy could be kept" : "can't be read now", privacy: .public); it is left alone")
    }

    private static func damagedCopy(of list: URL) -> URL { list.appendingPathExtension("bad") }
    /// The kept bytes that damaged lists named: an owner-only list of paths, read without the damaged copy.
    private static func damagedParts(of list: URL) -> URL { damagedCopy(of: list).appendingPathExtension("parts") }

    /// Nil when there is none, or none that can be used:
    /// - It can't be read now (the disk, permissions, too many open files): it may be fine, so it stays as it is, and nothing is
    ///   saved over it (`unreadLists`).
    /// - It was read, and is damaged: the next save would write over it, so a copy is kept beside it, the last one only.
    private func readList<Record: Decodable>(_: Record.Type, at url: URL) -> [Record]? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            isNoLongerUnread(url)
            return nil
        } catch {
            leaveUnread(url, isDamaged: false)
            return nil
        }
        if let records = try? JSONDecoder().decode([Record].self, from: data) {
            isNoLongerUnread(url)
            return records
        }
        // Nothing is replaced before what it is needed for is written.
        guard let earlier = Self.readParts(of: url),
              Self.save(Set(earlier + Self.keptBytes(namedIn: data)).sorted(), to: Self.damagedParts(of: url)),
              Self.write(data, to: Self.damagedCopy(of: url)) else {
            leaveUnread(url, isDamaged: true)
            return nil
        }
        try? FileManager.default.removeItem(at: url)
        isNoLongerUnread(url)
        Self.log.error("A saved list of downloads is damaged; a copy was kept")
        return nil
    }

    private func isNoLongerUnread(_ list: URL) {
        unreadLists.remove(list)
        uncopiedLists.remove(list)
    }

    /// Nil: there is a list, and it can't be read now.
    private static func readParts(of list: URL) -> [String]? {
        do {
            let data = try Data(contentsOf: damagedParts(of: list))
            return (try? JSONDecoder().decode([String].self, from: data)) ?? []
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        } catch {
            return nil
        }
    }

    /// Most of a damaged list that is looked through, on the main thread (again at a save, when no copy could be kept). A real one is a few KB for each
    /// paused download; what a longer one names after this stays on disk.
    nonisolated static let mostDamagedBytesRead = 8 * 1_024 * 1_024

    /// The hidden files of kept bytes a damaged list names, as far as it can be made out: only ones Aere named, in the folder of a
    /// download on the list. Each string is read on its own, so an open quote before it doesn't hide it.
    nonisolated static func keptBytes(namedIn list: Data) -> [String] {
        let list = Data(list.prefix(mostDamagedBytesRead))
        func strings(_ name: String) -> [String] {
            let key = Data("\"\(name)\":\"".utf8)
            var found: [String] = [], next = list.startIndex
            while let hit = list.range(of: key, in: next..<list.endIndex) {
                next = hit.upperBound
                var end = next
                // (Longer than any path: its end is lost.)
                let last = min(list.endIndex, next + 8_192)
                while end < last, list[end] != UInt8(ascii: "\"") { end += list[end] == UInt8(ascii: "\\") ? 2 : 1 }
                guard end < last, let text = try? JSONDecoder().decode(String.self, from: Data(list[(next - 1)...end])) else { continue }
                found.append(text)
            }
            return found
        }
        func folder(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
        let folders = Set(strings("destination").map(folder))
        return strings("partial").filter { folders.contains(folder($0)) && isKeptBytesPath($0) }
    }

    /// An absolute path, spelled out, with exactly the name Aere gives kept bytes.
    nonisolated static func isKeptBytesPath(_ path: String) -> Bool {
        let parts = path.components(separatedBy: "/")
        return parts.first == "" && !parts.contains("..") && !parts.contains(".") && isPartialFileName(parts.last ?? "")
    }

    /// Any clearing: whose history they hold, and from when, can't be told from damaged text, so it is all of it, with the bytes only
    /// they name (nobody can resume those once the copy is gone, whichever profile they were of).
    private func forgetUnreadableLists() {
        // A list that couldn't be read before: if it can be now, its downloads are cleared like the others.
        let wasUnread = !unreadLists.isEmpty
        readUnreadLists()
        let finished = finishedStoreURL.map(Self.files(ofList:)) ?? [], files = (pausedStoreURL.map(Self.files(ofList:)) ?? []) + finished
        // Else the finished ones go unread: they say which sites were visited. (A clearing keeps paused downloads, and those of a
        // deleted profile go with their bytes when the list is read.) A damaged one goes like its copy would.
        var bytes: [String] = []
        for list in files where unreadLists.contains(list) && (finished.contains(list) || uncopiedLists.contains(list)) {
            if let data = try? Data(contentsOf: list) { bytes += Self.keptBytes(namedIn: data) }
            if (try? FileManager.default.removeItem(at: list)) != nil { isNoLongerUnread(list) }
        }
        if wasUnread {
            saveFinishedDownloads()
            savePausedDownloads()
        }
        let inUse = Set((items + takenOff.values.map(\.item)).compactMap { $0.partialFile?.standardizedFileURL })
        func forget(_ paths: [String]) {
            for path in paths where Self.isKeptBytesPath(path) {
                let file = URL(fileURLWithPath: path, isDirectory: false)
                if !inUse.contains(file.standardizedFileURL) { Self.removePartialFile(at: file) }
            }
        }
        forget(bytes)
        for list in files {
            // The copy has the addresses: it goes first, and needn't be read for it.
            try? FileManager.default.removeItem(at: Self.damagedCopy(of: list))
            // It says no more than the hidden files' own names do: kept for the next clearing when it can't be read now.
            guard let paths = Self.readParts(of: list) else { continue }
            forget(paths)
            try? FileManager.default.removeItem(at: Self.damagedParts(of: list))
        }
    }

    /// Clear Browsing Data and Forget This Site: the list says which sites were visited. The files stay.
    func forgetFinished(profileID: UUID, since: Date? = nil, where matches: (DownloadItem) -> Bool = { _ in true }) {
        forgetUnreadableLists()
        func isCleared(_ item: DownloadItem) -> Bool {
            item.profile?.id == profileID && !item.status.isActive && since.map { item.startedAt >= $0 } ?? true && matches(item)
        }
        forgetTakenOff(where: isCleared)
        letGo(Set(takeOff(items.filter(isCleared))))
    }

    /// An empty list leaves no file.
    @discardableResult
    private static func save<Record: Encodable>(_ records: [Record], to url: URL) -> Bool {
        guard !records.isEmpty else {
            try? FileManager.default.removeItem(at: url)
            return true
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys  // a download's `destination` comes before its `partial` (`keptBytes(namedIn:)`)
        guard let data = try? encoder.encode(records) else { return false }
        return write(data, to: url)
    }

    /// Written owner-only from the start, then renamed over.
    private static func write(_ data: Data, to url: URL) -> Bool {
        let folder = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temporary = folder.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600])
        else { return false }
        if rename(temporary.path, url.path) == 0 { return true }
        try? FileManager.default.removeItem(at: temporary)
        return false
    }

    /// Drops every download that isn't running from the list (files stay on disk); `matching` limits it to the
    /// items a window lists.
    func clearInactive(matching: (DownloadItem) -> Bool = { _ in true }) {
        letGo(Set(takeOff(items.filter(matching))))
    }

    /// Its downloads leave the list.
    func profileWasDeleted(_ id: UUID) {
        forgetUnreadableLists()
        discardItems(ofProfiles: [id])
    }

    /// An incognito window closed: its downloads leave the list. Finished files stay on disk (the user saved
    /// them); running ones are cancelled and their partial files removed, like a closed incognito session in
    /// other browsers.
    func discardItems(ofProfiles profileIDs: Set<UUID>) {
        forgetTakenOff { $0.profile.map { profileIDs.contains($0.id) } ?? false }
        let leaving = items.filter { $0.profile.map { profileIDs.contains($0.id) } ?? false }
        guard !leaving.isEmpty else { return }
        leaving.forEach(cancel)
        // (Review 2026-12-13) A failed one's kept bytes go too (cancel only stops running and paused ones).
        for item in leaving where !item.status.isActive { forgetPausedBytes(item) }
        let ids = Set(leaving.map(\.id))
        items.removeAll { ids.contains($0.id) }
        saveFinishedDownloads()
    }

    /// (Decisions 2026-12-13) A deleted profile: its paused downloads are cancelled and its failed ones lose Try Again
    /// (starting them again would bring the deleted data store back).
    func forgetProfile(_ profileID: UUID) {
        for item in items where item.profile?.id == profileID {
            if item.status == .paused {
                cancel(item)
            } else if !item.status.isActive {
                forgetPausedBytes(item)
                item.restartURL = nil
            }
        }
    }

    /// (Tidy Downloads) Renames finished downloads when the user switched that on (a no-op otherwise).
    @ObservationIgnored private(set) lazy var tidier = DownloadTidier(center: self)

    /// What is where a download was saved.
    enum FileNow {
        /// It never finished, so there is no file.
        case never
        /// The file as it was saved.
        case same
        /// The person changed it, or another file has its name now. Removing the download leaves it alone.
        case other
        /// It was moved, renamed or deleted, or its disk is away.
        case gone
    }

    static func file(of item: DownloadItem) -> FileNow {
        guard item.status == .finished, let destination = item.destination else { return .never }
        if let signature = item.finishedSignature, FileSignature(of: destination) == signature { return .same }
        var info = stat()
        return lstat(destination.path, &info) != 0 && [ENOENT, ENOTDIR].contains(errno) ? .gone : .other
    }

    /// (Tidy Downloads) Whether `item`'s file is still the one that finished: there, regular, same size, date and inode.
    func fileIsUnchanged(_ item: DownloadItem) -> Bool { Self.file(of: item) == .same }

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
        saveFinishedDownloads()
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
        saveFinishedDownloads()
        return true
    }

    private func finish(_ item: DownloadItem) {
        if let destination = item.destination { reservedPaths.remove(destination.standardizedFileURL.path) }
        detach(item)
    }

    /// Stops following the item's WebKit download (the name stays reserved: a paused download keeps its name).
    private func detach(_ item: DownloadItem) {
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
        // (Decisions 2026-12-13) Try Again / a Resume from the beginning: the same folder and name as before, never the
        // save panel again (a name taken meanwhile gets a number; a folder that is gone falls back to Downloads).
        if let item = itemsByDownload[ObjectIdentifier(download)], let target = item.restartTarget {
            item.restartTarget = nil
            reservedPaths.remove(target.standardizedFileURL.path)
            // (Review 2026-12-13) The server sent no file (an expired link, a 404, an error page, nothing left to send):
            // nothing is written and the kept bytes stay for another Try Again. Kept bytes that already are the whole
            // file (paused at the very end: 416 "nothing left") simply finish.
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                itemsByDownload[ObjectIdentifier(download)] = nil
                completionHandler(nil)
                if http.statusCode == 416, let partial = item.partialFile, let size = Self.fileSize(partial), size > 0,
                   Self.totalLength(of: response) == size, let destination = placeAssembled(partial, at: target, for: item) {
                    item.destination = destination
                    item.filename = destination.lastPathComponent
                    item.partialFile = nil
                    item.continuesFrom = nil
                    markFinished(item, pageURL: item.pageURL)
                } else {
                    item.continuesFrom = nil
                    item.status = .failed("The site didn’t send the file (error \(http.statusCode)).")
                    detach(item)
                }
                savePausedDownloads()
                return
            }
            // (Decisions 2026-12-13) The rest of a kept file: written to a hidden file next to it, added on at the end.
            if let offset = item.continuesFrom, let partial = item.partialFile,
               Self.isRangeAnswer(response, from: offset) {
                let rest = Self.partialURL(for: target, id: item.id, kind: "rest")
                try? FileManager.default.removeItem(at: rest)
                item.restFile = rest
                if let total = Self.totalLength(of: response), total > 0 {
                    item.progressBase = min(1, max(0, Double(offset) / Double(total)))
                }
                _ = partial
                reservedPaths.insert(target.standardizedFileURL.path)
                completionHandler(rest)
                return
            }
            // A whole file instead (the server ignores ranges, or the file changed): the kept bytes go.
            if item.continuesFrom != nil {
                forgetPausedBytes(item)
                item.progress = 0
            }
            Self.noteValidator(of: response, in: item)
            let destination = restartDestination(for: target, item: item)
            reservedPaths.insert(destination.standardizedFileURL.path)
            item.filename = destination.lastPathComponent
            item.destination = destination
            completionHandler(destination)
            return
        }
        let isSavedPage = itemsByDownload[ObjectIdentifier(download)]?.isSavedPage == true
        // (A PDF a form asked for may be a page now.)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 200
        if isSavedPage, !(200..<300).contains(code) || response.mimeType?.lowercased() != "application/pdf",
           let item = itemsByDownload.removeValue(forKey: ObjectIdentifier(download)) {
            completionHandler(nil)
            item.status = .failed("The site didn’t send the file" + ((200..<300).contains(code) ? "." : " (error \(code))."))
            detach(item)
            return
        }
        if asksWhereToSave() || isSavedPage, let savePanelPresenter {
            if let item = itemsByDownload[ObjectIdentifier(download)] { Self.noteValidator(of: response, in: item) }
            askForDestination(download, suggestedFilename: suggestedFilename, presenter: savePanelPresenter,
                              completionHandler: completionHandler)
            return
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = Self.uniqueDestination(for: suggestedFilename, in: directory, reserved: reservedPaths)
        reservedPaths.insert(destination.standardizedFileURL.path)
        if let item = itemsByDownload[ObjectIdentifier(download)] {
            Self.noteValidator(of: response, in: item)
            item.filename = destination.lastPathComponent
            item.destination = destination
        }
        completionHandler(destination)
    }

    /// (Decisions 2026-12-13) Remembers the response's strong ETag, else its Last-Modified (what `If-Range` accepts).
    static func noteValidator(of response: URLResponse, in item: DownloadItem) {
        guard let http = response as? HTTPURLResponse else { return }
        let etag = http.value(forHTTPHeaderField: "ETag").flatMap { $0.hasPrefix("W/") || $0.isEmpty ? nil : $0 }
        item.validator = etag ?? http.value(forHTTPHeaderField: "Last-Modified")
    }

    /// A 206 whose `Content-Range` starts exactly at `offset`.
    nonisolated static func isRangeAnswer(_ response: URLResponse, from offset: Int64) -> Bool {
        guard let http = response as? HTTPURLResponse, http.statusCode == 206,
              let range = http.value(forHTTPHeaderField: "Content-Range") else { return false }
        return range.lowercased().hasPrefix("bytes \(offset)-")
    }

    /// The whole file's length from a 206's `Content-Range` (".../total").
    nonisolated static func totalLength(of response: URLResponse) -> Int64? {
        guard let http = response as? HTTPURLResponse, let range = http.value(forHTTPHeaderField: "Content-Range"),
              let total = range.split(separator: "/").last else { return nil }
        return Int64(total)
    }

    private func restartDestination(for target: URL, item: DownloadItem) -> URL {
        let folder = target.deletingLastPathComponent()
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return Self.uniqueDestination(for: target.lastPathComponent, in: directory, reserved: reservedPaths)
        }
        let path = target.standardizedFileURL.path
        if item.replacesExisting, !reservedPaths.contains(path), Self.isRegularFile(target), let aside = Self.setAside(target) {
            replacedFiles[item.id] = aside
            return target.standardizedFileURL
        }
        return Self.uniqueDestination(for: target.lastPathComponent, in: folder, reserved: reservedPaths)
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
        let window = download.webView?.shownWindow ?? NSApp.keyWindow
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
            completionHandler(self.reserve(chosen, for: item))
        }
    }

    /// Holds the place picked in the save panel for `item`; what it is saved as (a numbered name if that one is taken by a
    /// folder or a running download).
    private func reserve(_ chosen: URL, for item: DownloadItem?) -> URL {
        var destination = chosen.standardizedFileURL
        var isFolder: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: destination.path, isDirectory: &isFolder)
        var replaced: URL?
        if exists, !isFolder.boolValue, !reservedPaths.contains(destination.path), item != nil {
            replaced = Self.setAside(destination)
        }
        if reservedPaths.contains(destination.path) || (exists && replaced == nil) {
            destination = Self.uniqueDestination(for: destination.lastPathComponent,
                                                 in: destination.deletingLastPathComponent(), reserved: reservedPaths)
        }
        if let item, let replaced { replacedFiles[item.id] = replaced }
        reservedPaths.insert(destination.standardizedFileURL.path)
        if let item {
            item.filename = destination.lastPathComponent
            item.destination = destination
            item.askedWhereToSave = true
        }
        return destination
    }

    // MARK: A file the page holds already

    /// (Basics) Saves a file WebKit hands over whole (the Save button on an open PDF): in the list, with a notice, named and
    /// marked as from the web like any download. It can't be asked for again, so it has no Pause and no Try Again.
    func save(_ data: Data, suggestedFilename: String, mimeType: String?, sourceURL: URL?, profile: TabProfile?,
              pageURL: URL?, pageTitle: String?, over window: NSWindow?) {
        let response = URLResponse(url: sourceURL ?? URL(filePath: "/"), mimeType: mimeType, expectedContentLength: data.count,
                                   textEncodingName: nil)
        let name = Self.filename(suggested: suggestedFilename, response: response, requestURL: sourceURL)
        let item = DownloadItem(sourceURL: sourceURL, profile: profile, pageTitle: pageTitle)
        item.pageURL = pageURL
        if asksWhereToSave(), let savePanelPresenter {
            let request = SavePanelRequest(purpose: .download, suggestedFilename: Self.sanitizedFilename(name),
                                           allowedContentTypes: [], directory: directory, title: "Save Download")
            return savePanelPresenter(request, window ?? NSApp.keyWindow) { [weak self] chosen in
                guard let self, let chosen, chosen.isFileURL else { return }
                self.write(data, to: self.reserve(chosen, for: item), for: item)
            }
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = Self.uniqueDestination(for: name, in: directory, reserved: reservedPaths)
        reservedPaths.insert(destination.standardizedFileURL.path)
        item.filename = destination.lastPathComponent
        item.destination = destination
        write(data, to: destination, for: item)
    }

    private func write(_ data: Data, to destination: URL, for item: DownloadItem) {
        list(item)
        // Under a hidden name first: nothing incomplete stands under the real one, and a cancelled one touches no other file.
        let partial = Self.partialURL(for: destination, id: item.id)
        closing.insert(item.id)
        Task { [weak self] in
            var problem = await Task.detached { () -> String? in
                do { try data.write(to: partial, options: .withoutOverwriting) } catch { return error.localizedDescription }
                return nil
            }.value
            guard let self else { return }
            defer { self.closing.remove(item.id) }
            if problem == nil, item.status == .inProgress {
                do { try FileManager.default.moveItem(at: partial, to: destination) } catch { problem = error.localizedDescription }
            }
            guard problem == nil, item.status == .inProgress else {
                Self.removePartialFile(at: partial)
                // (Cancelled, the name is free at once: a file that came there meanwhile stays, and the old one goes beside it.)
                if let replaced = self.replacedFiles.removeValue(forKey: item.id) {
                    let isTaken = FileManager.default.fileExists(atPath: destination.path) || (item.status != .inProgress
                        && self.reservedPaths.contains(destination.standardizedFileURL.path))
                    Self.restore(replaced, to: isTaken ? Self.uniqueDestination(for: destination.lastPathComponent, in: destination.deletingLastPathComponent(),
                                                                               reserved: self.reservedPaths) : destination)
                }
                if let problem, item.status == .inProgress {
                    item.status = .failed(problem)
                    self.finish(item)
                }
                return
            }
            self.markFinished(item, pageURL: item.pageURL)
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        let key = ObjectIdentifier(download)
        guard let item = itemsByDownload[key],
              item.status == .inProgress || (item.status == .paused && settling.contains(item.id)) else {
            itemsByDownload[key] = nil
            return
        }
        itemsByDownload[key] = nil
        // (SEC-W3) The page recorded when the download started, not whatever the tab shows now.
        let pageURL = item.pageURL
        // (Decisions 2026-12-13) A carried-on download: the rest is added to the kept bytes, which then take the real name.
        if let rest = item.restFile, let partial = item.partialFile, let destination = item.destination {
            detach(item)
            item.restFile = nil
            item.continuesFrom = nil
            // A Pause pressed just now loses to the finish (`settle` leaves an assembling item alone).
            item.status = .inProgress
            assembling.insert(item.id)
            settling.insert(item.id)
            Task { @MainActor [weak self] in
                let added = await Task.detached { Self.append(rest, to: partial) }.value
                guard let self else { return }
                self.assembling.remove(item.id)
                self.settling.remove(item.id)
                self.restartAfterSettling.remove(item.id)
                guard item.status == .inProgress else {
                    Self.removePartialFile(at: rest)
                    return
                }
                if added, let placed = self.placeAssembled(partial, at: destination, for: item) {
                    item.destination = placed
                    item.filename = placed.lastPathComponent
                    item.partialFile = nil
                    self.markFinished(item, pageURL: pageURL)
                } else {
                    Self.removePartialFile(at: rest)
                    self.forgetPausedBytes(item)
                    item.status = .failed("The file couldn’t be put together.")
                    self.finish(item)
                }
                self.savePausedDownloads()
            }
            return
        }
        markFinished(item, pageURL: pageURL)
        savePausedDownloads()
    }

    private func markFinished(_ item: DownloadItem, pageURL: URL?) {
        item.status = .finished
        item.progress = 1
        item.resumedByWebKit = false
        item.progressBase = 0
        finish(item)
        // (M12b QA) Replaced for real now: drop the set-aside copy of the old file (#123).
        if let replaced = replacedFiles.removeValue(forKey: item.id) {
            try? FileManager.default.removeItem(at: replaced.deletingLastPathComponent())
        }
        // (Security audit 2026-12-12, EN-4) Marked as downloaded from the web before anything can open it.
        if let destination = item.destination {
            Self.applyQuarantine(to: destination, sourceURL: item.sourceURL, pageURL: pageURL, isPrivate: item.isPrivate)
        }
        // (Tidy Downloads) The file is complete and closed: remember what it looks like, then maybe tidy its name.
        item.finishedSignature = item.destination.flatMap(FileSignature.init(of:))
        saveFinishedDownloads()
        tidier.consider(item)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if let item = itemsByDownload[ObjectIdentifier(download)], item.status == .inProgress {
            item.status = .failed(error.localizedDescription)
            detach(item)
            settling.insert(item.id)
            // (Decisions 2026-12-13) What arrived waits under a hidden name for Try Again (resume data, or a validator to
            // ask for the rest); otherwise (play-test 2026-12-13, #59) the cut-off file goes, so it never stays under its
            // real name looking complete. The file a "replace" set aside comes back (M12b QA). See `settle`.
            Task { @MainActor [weak self] in await self?.settle(item, resumeData: resumeData) }
        }
        itemsByDownload[ObjectIdentifier(download)] = nil
    }
}
