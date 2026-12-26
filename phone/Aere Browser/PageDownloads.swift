//
//  PageDownloads.swift
//  Aere Browser (iPhone)
//
//  Files from pages. They arrive also when their tab is closed meanwhile, and go on where they stopped. What is kept of them: `PhoneFiles`.
//

import AereBrowserKit
import Foundation
import WebKit

final class PageDownloads: NSObject, WKDownloadDelegate {
    weak var model: BrowserModel?
    let files: PhoneFiles

    init(folder: URL) {
        files = PhoneFiles(folder: folder, coming: .temporaryDirectory.appending(path: "downloads", directoryHint: .isDirectory))
    }

    /// Kept here: WebKit doesn't keep them, or the page they came from.
    private struct Run {
        let download: WKDownload
        let website: UUID
        let isPrivate: Bool
        /// Nil until the site has answered.
        var id: UUID?
        /// The page without a window that a file goes on from.
        var web: WKWebView?
    }
    private var runs: [ObjectIdentifier: Run] = [:]
    private var watching: Task<Void, Never>?
    /// How often each stopped by itself without getting further, how far it was, and when it may go on.
    private var stops: [UUID: (count: Int, got: Int64, next: Date)] = [:]
    /// A network takes a moment after it says that it is there. After the last one the person has to ask, or to come back.
    private static let waits = [3.0, 10, 30]

    var isRunning: Bool { !runs.isEmpty }

    func take(_ download: WKDownload, website: UUID, isPrivate: Bool) {
        runs[ObjectIdentifier(download)] = Run(download: download, website: website, isPrivate: isPrivate)
        download.delegate = self
    }

    // MARK: What WebKit says

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        guard let run = runs[ObjectIdentifier(download)] else { return nil }
        let answer = PhoneFileAnswer(response)
        if let id = run.id {
            switch files.answered(id, answer) {
            case .write(let url):
                watch()
                return url
            case .isWhole:
                runs[ObjectIdentifier(download)] = nil
                Task { await arrive(id) }
            case .again:
                runs[ObjectIdentifier(download)] = nil
                files.stopped(id, .byPerson)
                goOn(id)
            case .stop:
                runs[ObjectIdentifier(download)] = nil
                fail(id, "The site didn\u{2019}t send it.")
            }
            return nil
        }
        // (A page that says "not found" isn't the file.)
        guard answer.status < 400, let (id, url) = files.begin(suggestedFilename, answer, from: download.originalRequest, website: run.website, isPrivate: run.isPrivate) else {
            runs[ObjectIdentifier(download)] = nil
            if run.isPrivate, model?.isPrivateLocked == true { return nil }
            model?.say("\(PhonePageRules.title(suggestedFilename)) didn\u{2019}t arrive", detail: answer.status < 400 ? "There may be no room for it." : "The site didn\u{2019}t send it.")
            return nil
        }
        runs[ObjectIdentifier(download)]?.id = id
        watch()
        if model?.sheet != .library(.downloads), !(run.isPrivate && model?.isPrivateLocked == true) {
            let text = "Getting \(PhonePageRules.title(files[id]?.name))"
            if run.isPrivate { model?.say(text) } else { model?.say(text, button: "Show") { [weak self] in self?.model?.showDownloads() } }
        }
        return url
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let run = runs.removeValue(forKey: ObjectIdentifier(download)), let id = run.id else { return }
        measure(run)
        Task { await arrive(id) }
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        // (One that was told to stop isn't here any more.)
        guard let run = runs.removeValue(forKey: ObjectIdentifier(download)) else { return }
        guard let id = run.id else { return model?.say("The file didn\u{2019}t arrive", detail: "Try again from the page.") ?? () }
        measure(run)
        let error = error as NSError
        guard error.domain == NSURLErrorDomain, Self.cuts.contains(error.code), files[id]?.canGoOn == true else {
            return fail(id, error.domain == NSURLErrorDomain && Self.full.contains(error.code) || error.domain == NSPOSIXErrorDomain && error.code == Int(ENOSPC) ? "There may be no room for it." : nil)
        }
        files.stopped(id, .cut)
        wait(id)
    }

    /// It goes on by itself in a while. (Without a network that is when it is back, and iOS stops everything when the app is left.)
    private func wait(_ id: UUID) {
        guard let file = files[id] else { return }
        let last = stops[id], count = last.map { file.got > $0.got ? 0 : $0.count + 1 } ?? 0
        guard Self.waits.indices.contains(count) else {
            stops[id] = (count, file.got, .distantFuture)
            tell("\(PhonePageRules.title(file.name)) has stopped", nil, "Go On") { [weak self] in self?.goOn(id) }
            return
        }
        stops[id] = (count, file.got, .now + Self.waits[count])
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.waits[count] + 0.1))
            self?.model?.goOnWithFiles()
        }
    }

    private static let cuts: Set = [
        NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut, NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed,
        NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff, NSURLErrorCallIsActive, NSURLErrorResourceUnavailable,
    ]
    private static let full: Set = [NSURLErrorCannotCreateFile, NSURLErrorCannotOpenFile, NSURLErrorCannotWriteToFile]

    private func arrive(_ id: UUID) async {
        let isHere = await files.finished(id) != nil
        guard let file = files[id] else { return }
        if isHere {
            stops[id] = nil
            model?.arrived(file)
        } else if file.state == .failed { failed(file, "There may be no room for it.") } else if file.wasCut {
            // (Only a piece of the rest came.)
            guard file.got > stops[id]?.got ?? -1 else { return wait(id) }
            stops[id] = (0, file.got, .now)
            goOn(id)
        }
    }

    private func fail(_ id: UUID, _ why: String? = nil) {
        files.stopped(id, .failed)
        if let file = files[id] { failed(file, why) }
    }

    private func failed(_ file: PhoneFile, _ why: String?) {
        stops[file.id] = nil
        let text = "\(PhonePageRules.title(file.name)) didn\u{2019}t arrive"
        // Nothing in a private tab says later that it was there, nor over another Space while they are locked.
        if files.isPrivate(file.id) {
            files.remove([file.id])
            if model?.isPrivateLocked == true { return }
        }
        if file.canGoOn { tell(text, why, "Try Again") { [weak self] in self?.goOn(file.id) } } else { tell(text, why ?? "Try again from the page.") }
    }

    /// In the list its row says so already.
    private func tell(_ text: String, _ detail: String?, _ button: String? = nil, _ action: @escaping () -> Void = {}) {
        if model?.sheet == .library(.downloads) { model?.announce(text) } else { model?.say(text, detail: detail, button: button, action: action) }
    }

    // MARK: How far it is

    /// WebKit counts for itself: asked a few times a second, and only while something comes.
    private func watch() {
        guard watching == nil else { return }
        watching = Task { [weak self] in
            while let self, isRunning {
                runs.values.forEach(measure)
                try? await Task.sleep(for: .milliseconds(250))
            }
            self?.watching = nil
        }
    }

    private func measure(_ run: Run) {
        guard let id = run.id else { return }
        let progress = run.download.progress
        files.came(id, progress.completedUnitCount, of: progress.totalUnitCount > 0 ? progress.totalUnitCount : nil)
    }

    // MARK: What the person does

    func pause(_ id: UUID) {
        stop(id)
        files.stopped(id, .byPerson)
    }

    func goOn(_ id: UUID) {
        guard let model, let file = files[id], file.canGoOn, file.state == .paused || file.state == .failed else { return }
        // (Its data would come back with it.)
        guard model.sidebar.profiles.contains(where: { $0.website == file.website }) else {
            files.leaveBehind(id)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            guard let request = await files.goOn(id) else {
                if let file = files[id], file.state == .failed { failed(file, "There may be no room for it.") }
                return
            }
            let turn = files.turn(of: id), configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = model.websiteData(for: file.website)
            configuration.applicationNameForUserAgent = TabPage.agentName
            let web = WKWebView(frame: .zero, configuration: configuration)
            // (Not `await`: WebKit asks its delegate right after this.)
            web.startDownload(using: request) { [weak self] download in
                guard let self, files.isOn(id, turn) else { return download.cancel { _ in } }
                runs[ObjectIdentifier(download)] = Run(download: download, website: file.website, isPrivate: false, id: id, web: web)
                download.delegate = self
            }
        }
    }

    /// The person has come back to the app: all of it is tried again.
    func wake() { stops = [:] }

    /// What stopped by itself.
    func goOnByItself() {
        for file in files.cut where stops[file.id].map({ $0.next <= .now }) ?? true { goOn(file.id) }
    }

    /// Private tabs were closed, and what came from them is not to turn up later.
    func forgetPrivate() {
        let ids = files.hiddenIDs
        for (key, run) in runs where run.isPrivate {
            runs[key] = nil
            run.download.cancel { _ in }
        }
        files.remove(ids)
    }

    func remove(_ ids: Set<UUID>) {
        ids.forEach(stop)
        for id in ids { stops[id] = nil }
        files.remove(ids)
    }

    /// Nothing is heard of it after this.
    private func stop(_ id: UUID) {
        for (key, run) in runs where run.id == id {
            measure(run)
            runs[key] = nil
            run.download.cancel { _ in }
        }
    }

    #if DEBUG
    /// For pictures: one on its way, one that waits, one that didn't come, and three that are here.
    func showDemo() {
        files.remove(Set(files.files.map(\.id)))
        guard let website = model?.sidebar.space.profile, let day = Calendar.current.date(byAdding: .day, value: -4, to: .now) else { return }
        func add(_ name: String, _ size: Int, _ date: Date) { if let id = files.add(Data(count: size), named: name, website: website, isPrivate: false, now: date) { files.seen(id) } }
        add("Garden plan.png", 2_400_000, day)
        add("Field recording.m4a", 8_100_000, day.addingTimeInterval(60))
        add("Kettle manual.pdf", 640_000, .now.addingTimeInterval(-9))
        for (index, name) in ["Old maps.zip", "Paper sizes.pdf", "Launch calendar.pdf"].enumerated() {
            guard let (id, _) = files.begin(name, .init(length: 1000), from: URLRequest(url: URL(string: "https://site.example/\(index)")!), website: website, isPrivate: false) else { continue }
            files.came(id, 620, of: 1000)
            if index < 2 { files.stopped(id, index == 0 ? .failed : .byPerson) }
        }
    }
    #endif
}
