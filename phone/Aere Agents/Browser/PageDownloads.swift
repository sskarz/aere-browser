//
//  PageDownloads.swift
//  Aere Agents
//
//  (iPhone browser) Files from pages. They arrive also when their tab is closed meanwhile.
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
    /// Kept here: WebKit doesn't keep them, or the page they came from.
    private var running: [ObjectIdentifier: (download: WKDownload, file: URL?)] = [:]

    func take(_ download: WKDownload) {
        running[ObjectIdentifier(download)] = (download, nil)
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        // A folder of its own: two files may have one name, and WebKit doesn't write over one.
        let folder = URL.temporaryDirectory.appending(path: "downloads/\(UUID().uuidString)", directoryHint: .isDirectory)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
        let name = (suggestedFilename as NSString).lastPathComponent
        let file = folder.appending(path: name.isEmpty || name == ".." || name == "/" ? "File" : name, directoryHint: .notDirectory)
        running[ObjectIdentifier(download)]?.file = file
        model?.say("Getting \(PhonePageRules.title(file.lastPathComponent))")
        return file
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file = running.removeValue(forKey: ObjectIdentifier(download))?.file else { return }
        model?.arrived(DownloadedFile(url: file))
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        let name = running.removeValue(forKey: ObjectIdentifier(download))?.file.map { PhonePageRules.title($0.lastPathComponent) }
        model?.say("\(name ?? "The file") didn\u{2019}t arrive", detail: "Try again from the page.")
    }
}
