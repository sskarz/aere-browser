//
//  PageDownloads.swift
//  Aere Browser (iPhone)
//
//  Files from pages. They arrive also when their tab is closed meanwhile.
//

import AereBrowserKit
import Foundation
import WebKit

struct DownloadedFile: Identifiable {
    let url: URL
    var id: URL { url }
}

final class PageDownloads: NSObject, WKDownloadDelegate {
    weak var model: BrowserModel?
    /// What arrived stays here until the person has seen it, also when the app ends before that.
    private let folder: URL

    init(folder: URL) {
        self.folder = folder
        // Halves of files, from when the app ended in the middle of one. iOS empties this only when it likes.
        try? FileManager.default.removeItem(at: Self.coming)
    }

    private static let coming = URL.temporaryDirectory.appending(path: "downloads", directoryHint: .isDirectory)

    /// Kept here: WebKit doesn't keep them, or the page they came from.
    private var running: [ObjectIdentifier: (download: WKDownload, file: URL?)] = [:]

    func take(_ download: WKDownload) {
        running[ObjectIdentifier(download)] = (download, nil)
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        // A folder of its own: two files may have one name, and WebKit doesn't write over one.
        let folder = Self.coming.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
        let name = (suggestedFilename as NSString).lastPathComponent
        let file = folder.appending(path: name.isEmpty || name == ".." || name == "/" ? "File" : name, directoryHint: .notDirectory)
        running[ObjectIdentifier(download)]?.file = file
        model?.say("Getting \(PhonePageRules.title(file.lastPathComponent))")
        return file
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file = running.removeValue(forKey: ObjectIdentifier(download))?.file else { return }
        model?.arrived(DownloadedFile(url: keep(file) ?? file))
    }

    /// Something this app made itself. Nil: there is no room for it.
    func add(_ data: Data, named name: String) -> DownloadedFile? {
        let folder = Self.coming.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        // (A page's title can have anything in it, and be as long as it likes.)
        let end = (name as NSString).pathExtension, bad = CharacterSet(charactersIn: "/:\\").union(.controlCharacters)
        let start = (name as NSString).deletingPathExtension.components(separatedBy: bad).joined(separator: " ").prefix(80).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let file = folder.appending(path: "\(start.isEmpty ? "Page" : start).\(end)", directoryHint: .notDirectory)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil, (try? data.write(to: file)) != nil else { return nil }
        return DownloadedFile(url: keep(file) ?? file)
    }

    /// Out of the folder that iOS empties.
    private func keep(_ file: URL) -> URL? {
        var folder = folder
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        let old = file.deletingLastPathComponent(), new = folder.appending(path: old.lastPathComponent, directoryHint: .isDirectory)
        guard (try? FileManager.default.moveItem(at: old, to: new)) != nil else { return nil }
        return new.appending(path: file.lastPathComponent, directoryHint: .notDirectory)
    }

    /// Those nobody has seen yet, the oldest first.
    func arrived() -> [DownloadedFile] {
        let files = FileManager.default
        let folders = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        let dated = folders.map { (url: $0, date: (try? $0.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast) }
        return dated.sorted { $0.date < $1.date }.compactMap { try? files.contentsOfDirectory(at: $0.url, includingPropertiesForKeys: nil).first }.map(DownloadedFile.init)
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        let name = running.removeValue(forKey: ObjectIdentifier(download))?.file.map { PhonePageRules.title($0.lastPathComponent) }
        model?.say("\(name ?? "The file") didn\u{2019}t arrive", detail: "Try again from the page.")
    }
}
