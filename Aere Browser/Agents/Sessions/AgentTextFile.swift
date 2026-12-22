//
//  AgentTextFile.swift
//  Aere Browser
//
//  (2026-12-22, Sanskar's call) A text file an agent opened with `navigate` on a site it may read (`AgentSafety.showsAsText`): a
//  CSV export the site sends as a download. WebKit locks an attachment it shows in the tab (no script world runs in it, so the
//  agent couldn't read it), so its bytes are taken instead, from the very request the tab made, and shown in the tab as plain text
//  under the file's own address. They pass through a temporary file that is deleted before the text is on screen; nothing reaches
//  Downloads, the download list or History's downloads.
//

import Foundation
import WebKit

@MainActor
final class AgentTextFile: NSObject, WKDownloadDelegate {
    /// The largest file shown. A bigger one is an error, not a download.
    nonisolated static let maxBytes = 10_000_000
    nonisolated static let timeout: TimeInterval = 25

    /// The file on its way in each tab (WebKit keeps no download's delegate).
    private static var opening: [UUID: AgentTextFile] = [:]

    /// Whether `tab` is about to show a text file (the session's `navigate` waits for it).
    static func isOpening(_ tab: WebKitTab) -> Bool { tab.textFileURL != nil || opening[tab.id] != nil }

    static func open(_ download: WKDownload, response: URLResponse, in tab: WebKitTab) {
        drop(tab)
        let file = AgentTextFile(download, response: response, tab: tab)
        opening[tab.id] = file
        download.delegate = file
        file.start()
    }

    /// The tab goes somewhere else, or the person has it now: the file no longer replaces what it shows.
    static func drop(_ tab: WebKitTab) { drop(id: tab.id) }
    static func drop(id: UUID) { opening[id]?.end(failure: nil) }

    private weak var tab: WebKitTab?
    private let session: AgentSessionID?
    private let serial: Int
    private let tabID: UUID
    private let download: WKDownload
    private let response: URLResponse
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aere-text-\(UUID().uuidString)", isDirectory: true)
    private var file: URL { folder.appendingPathComponent("file") }
    private var timer: DispatchWorkItem?
    private var closeToken: UUID?
    private var isOver = false

    private init(_ download: WKDownload, response: URLResponse, tab: WebKitTab) {
        self.download = download
        self.response = response
        self.tab = tab
        tabID = tab.id
        session = tab.state.agentControl?.sessionID
        serial = tab.documentSerial
    }

    /// The tab still shows what it did when the file was asked for, and the same agent still drives it.
    private var isWanted: Bool {
        guard let tab, !tab.isClosed, let control = tab.state.agentControl else { return false }
        return control.sessionID == session && !control.isPaused && tab.documentSerial == serial
    }

    private func start() {
        closeToken = tab?.watchClose { [weak self] in self?.end(failure: nil) }
        let timer = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.end(failure: "It took too long to arrive.") } }
        self.timer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.timeout, execute: timer)
    }

    // MARK: WKDownloadDelegate

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping @MainActor (URL?) -> Void) {
        guard !isOver else { return completionHandler(nil) }
        guard response.expectedContentLength <= Int64(Self.maxBytes) else {
            completionHandler(nil)
            return end(failure: Self.tooBig)
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            completionHandler(nil)
            return end(failure: "There is no room to load it.")
        }
        completionHandler(file)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard !isOver else { return }
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        guard size <= Self.maxBytes else { return end(failure: Self.tooBig) }
        guard let data = try? Data(contentsOf: file) else { return end(failure: "It couldn't be read.") }
        show(data)
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        end(failure: "It didn't arrive.")
    }

    // MARK: Showing it

    private static let tooBig = "It is larger than \(maxBytes / 1_000_000) MB."

    private func show(_ data: Data) {
        let isWanted = self.isWanted, webView = tab?.webView
        end(failure: nil)
        guard isWanted, let webView, let url = response.url,
              let page = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                         headerFields: ["Content-Type": "text/plain; charset=\(Self.charset(data, response: response))"])
        else { return }
        webView.loadSimulatedRequest(URLRequest(url: url), response: page, responseData: data)
    }

    /// The site's own answer, else UTF-8 when the bytes are that, else what old exports use.
    nonisolated static func charset(_ data: Data, response: URLResponse) -> String {
        if let named = response.textEncodingName, !named.isEmpty,
           named.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_:.".contains($0)) }) { return named }
        return String(data: data, encoding: .utf8) != nil ? "utf-8" : "windows-1252"
    }

    /// Everything of the load goes; `failure` (a full sentence) is shown in the tab and is `navigate`'s error.
    private func end(failure: String?) {
        guard !isOver else { return }
        isOver = true
        timer?.cancel()
        download.cancel(nil)  // (nothing on a finished one)
        try? FileManager.default.removeItem(at: folder)
        if let closeToken { tab?.unwatchClose(closeToken) }
        if Self.opening[tabID] === self { Self.opening[tabID] = nil }
        if let failure, isWanted, let tab {
            tab.state.navigationFailure = NavigationFailure(title: "This file can't be shown", message: failure, failingURL: response.url,
                                                            domain: "AereTextFile", code: 0)
        }
        AgentTabEvents.signal(tabID)
    }
}
