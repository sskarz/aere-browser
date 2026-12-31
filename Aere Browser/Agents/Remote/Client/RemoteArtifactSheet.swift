//
//  RemoteArtifactSheet.swift
//  Aere Browser
//
//  Shows an artifact that lives on another Mac inside a sandboxed WebKit sheet, enforcing the same
//  `ArtifactRules` CSP and relative-path checks as local artifacts. Supports renaming, duplicating,
//  restoring an older version, and deleting via `RemoteRequest.artifactEdit`.
//

import AereAgentKit
import AppKit
import WebKit

@MainActor
final class RemoteArtifactSheet: NSWindowController, WKNavigationDelegate, WKUIDelegate {
    private let link: RemoteMachineLink
    private let place: UUID
    private let artifactID: UUID
    private var info: RemoteArtifact?
    private var shownVersion: Int = 1
    private var webView: WKWebView?
    private var handler: RemoteArtifactSchemeHandler?
    private let titleLabel = ScribbleLabels.body("Loading\u{2026}", size: 14, swatch: .ink, weight: .semibold)
    private let metaLabel = ScribbleLabels.body("", size: 11.5)
    private let statusLabel = SettingsText.wrapping(ScribbleLabels.body("Loading from the other Mac\u{2026}", size: 12.5))
    private let versionsButton = ScribbleMenuButton.flat(identifier: "aere.remote.artifact.versions", title: "Versions")
    private let actionsButton = ScribbleMenuButton.flat(identifier: "aere.remote.artifact.actions", title: "Actions")
    private let closeButton = ScribbleNSButton.flat("Close", identifier: "aere.remote.artifact.close", target: nil, action: nil)
    private let contentHost = FlippedDrawnView(frame: .zero)
    var onNotice: ((String) -> Void)?
    var onOpenLink: ((URL) -> Void)?
    private static var activeSheets: [ObjectIdentifier: RemoteArtifactSheet] = [:]

    static func show(artifact id: UUID, title: String?, in place: UUID, link: RemoteMachineLink, over window: NSWindow,
                     onOpenLink: ((URL) -> Void)? = nil, onNotice: ((String) -> Void)? = nil) {
        let controller = RemoteArtifactSheet(artifact: id, title: title, in: place, link: link)
        controller.onOpenLink = onOpenLink
        controller.onNotice = onNotice
        guard let sheet = controller.window else { return }
        let key = ObjectIdentifier(sheet)
        activeSheets[key] = controller
        window.beginSheet(sheet) { _ in
            MainActor.assumeIsolated {
                controller.cleanup()
                activeSheets.removeValue(forKey: key)
            }
        }
        controller.load()
    }

    init(artifact id: UUID, title: String?, in place: UUID, link: RemoteMachineLink) {
        self.artifactID = id
        self.place = place
        self.link = link
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 820, height: 600),
                            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        panel.title = title ?? "Artifact"
        panel.minSize = NSSize(width: 520, height: 380)
        super.init(window: panel)
        titleLabel.stringValue = title ?? "Artifact"
        titleLabel.lineBreakMode = .byTruncatingTail
        metaLabel.stringValue = "On \(link.name)"
        statusLabel.alignment = .center
        versionsButton.usePopUpLook()
        versionsButton.menuProvider = { [weak self] in self?.versionsMenu() ?? NSMenu() }
        actionsButton.usePopUpLook()
        actionsButton.menuProvider = { [weak self] in self?.actionsMenu() ?? NSMenu() }
        closeButton.target = self
        closeButton.action = #selector(closePressed)

        let root = FlippedDrawnView(frame: panel.contentView?.bounds ?? .zero)
        root.autoresizingMask = [.width, .height]
        ScribbleLabels.identify(root, "aere.remote.artifact", label: "Artifact")
        let bar = FlippedDrawnView(frame: NSRect(x: 0, y: 0, width: root.bounds.width, height: 50))
        bar.autoresizingMask = [.width, .maxYMargin]
        [titleLabel, metaLabel, versionsButton, actionsButton, closeButton].forEach(bar.addSubview)
        contentHost.frame = NSRect(x: 0, y: 50, width: root.bounds.width, height: root.bounds.height - 50)
        contentHost.autoresizingMask = [.width, .height]
        contentHost.addSubview(statusLabel)
        [bar, contentHost].forEach(root.addSubview)
        panel.contentView = root
        layoutBar(in: bar)
        layoutStatus()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func layoutBar(in bar: NSView) {
        titleLabel.frame = NSRect(x: 16, y: 8, width: 320, height: 20)
        titleLabel.autoresizingMask = [.width, .maxYMargin]
        metaLabel.frame = NSRect(x: 16, y: 27, width: 320, height: 15)
        metaLabel.autoresizingMask = [.width, .maxYMargin]
        closeButton.frame = NSRect(x: bar.bounds.width - 80, y: 12, width: 64, height: 26)
        closeButton.autoresizingMask = [.minXMargin, .maxYMargin]
        actionsButton.frame = NSRect(x: closeButton.frame.minX - 88, y: 12, width: 80, height: 26)
        actionsButton.autoresizingMask = [.minXMargin, .maxYMargin]
        versionsButton.frame = NSRect(x: actionsButton.frame.minX - 104, y: 12, width: 96, height: 26)
        versionsButton.autoresizingMask = [.minXMargin, .maxYMargin]
    }

    private func layoutStatus() {
        statusLabel.frame = NSRect(x: 40, y: max(40, contentHost.bounds.height / 2 - 30), width: max(80, contentHost.bounds.width - 80), height: 60)
        statusLabel.autoresizingMask = [.width, .minYMargin, .maxYMargin]
    }

    private func load(version: Int? = nil) {
        statusLabel.stringValue = "Loading from \(link.name)\u{2026}"
        statusLabel.isHidden = false
        link.fetchArtifact(RemoteArtifactAsk(artifactID), in: place) { [weak self] answer in
            guard let self else { return }
            switch answer.state {
            case .gone:
                self.statusLabel.stringValue = "This artifact was deleted on \(self.link.name)."
            case .missing:
                self.statusLabel.stringValue = "This artifact couldn\u{2019}t be found on \(self.link.name)."
            case .later:
                self.statusLabel.stringValue = "\(self.link.name) couldn\u{2019}t send this artifact right now."
            case .here:
                self.info = answer
                self.titleLabel.stringValue = answer.title ?? self.titleLabel.stringValue
                self.window?.title = self.titleLabel.stringValue
                let targetVersion = version ?? answer.version ?? 1
                self.versionsButton.title = "v\(targetVersion)"
                self.metaLabel.stringValue = [answer.kind?.capitalized, "v\(targetVersion)", "On \(self.link.name)"].compactMap { $0 }.joined(separator: " \u{00B7} ")
                let entry = answer.versions?.first(where: { $0.version == targetVersion })?.view ?? answer.view ?? answer.file ?? "index.html"
                self.showWebView(version: targetVersion, entry: entry, kind: answer.kind)
            }
        }
    }

    private func showWebView(version: Int, entry: String, kind: String?) {
        shownVersion = version
        webView?.stopLoading()
        webView?.configuration.userContentController.removeAllContentRuleLists()
        webView?.removeFromSuperview()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let schemeHandler = RemoteArtifactSchemeHandler(artifactID: artifactID, version: version, place: place, link: link, ownOnly: kind != "page")
        self.handler = schemeHandler
        config.setURLSchemeHandler(schemeHandler, forURLScheme: ArtifactRules.scheme)
        let web = WKWebView(frame: contentHost.bounds, configuration: config)
        web.autoresizingMask = [.width, .height]
        web.navigationDelegate = self
        web.uiDelegate = self
        let script = WKUserScript(source: ArtifactRules.script, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        config.userContentController.addUserScript(script)
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "aere-remote-artifact", encodedContentRuleList: ArtifactRules.siteRules) { [weak self, weak web] list, _ in
            MainActor.assumeIsolated {
                guard let self, let web, self.webView === web else { return }
                if let list { web.configuration.userContentController.add(list) }
                guard let url = ArtifactRules.url(self.artifactID, version: version, file: entry) else {
                    self.statusLabel.stringValue = "This artifact\u{2019}s address isn\u{2019}t valid."
                    return
                }
                self.statusLabel.isHidden = true
                web.load(URLRequest(url: url))
            }
        }
        contentHost.addSubview(web)
        webView = web
    }

    private func versionsMenu() -> NSMenu {
        let menu = NSMenu()
        let versions = info?.versions ?? []
        let latest = info?.version
        for (index, item) in versions.enumerated() {
            let label = "v\(item.version)" + (item.by.isEmpty ? "" : " \u{00B7} \(item.by)") + (item.note.isEmpty ? "" : " \u{2014} \(item.note)")
            let entry = menu.addAction(label, "aere.menu.remote.artifact.v.\(index)") { [weak self] in
                guard let self else { return }
                self.versionsButton.title = "v\(item.version)"
                self.showWebView(version: item.version, entry: item.view, kind: self.info?.kind)
            }
            entry.state = item.version == shownVersion ? .on : .off
            if let latest, item.version != latest {
                menu.addAction("Make v\(item.version) Latest", "aere.menu.remote.artifact.restore.\(index)") { [weak self] in
                    guard let self else { return }
                    self.link.press({ .artifactEdit(id: $0, project: self.place, artifact: self.artifactID, .makeLatest(version: item.version)) }) { [weak self] problem in
                        if let problem { self?.onNotice?(problem) } else { self?.load() }
                    }
                }
            }
        }
        if versions.isEmpty { menu.addItem(withTitle: "No versions", action: nil, keyEquivalent: "").isEnabled = false }
        return menu
    }

    private func actionsMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addAction("Rename\u{2026}", "aere.menu.remote.artifact.rename") { [weak self] in
            guard let self, let window = self.window else { return }
            RemoteSettings.askName("Rename Artifact", note: "It is called that on \(self.link.name).", name: self.titleLabel.stringValue, in: window) { [weak self] newName in
                guard let self else { return }
                self.link.press({ .artifactEdit(id: $0, project: self.place, artifact: self.artifactID, .rename(newName)) }) { [weak self] problem in
                    if let problem { self?.onNotice?(problem) } else { self?.titleLabel.stringValue = newName; self?.window?.title = newName }
                }
            }
        }
        menu.addAction("Duplicate", "aere.menu.remote.artifact.duplicate") { [weak self] in
            guard let self else { return }
            self.link.press({ .artifactEdit(id: $0, project: self.place, artifact: self.artifactID, .duplicate(as: UUID())) }) { [weak self] problem in
                self?.onNotice?(problem ?? "Duplicated on \(self?.link.name ?? "that Mac").")
            }
        }
        menu.addItem(.separator())
        menu.addAction("Delete\u{2026}", "aere.menu.remote.artifact.delete") { [weak self] in
            guard let self, let window = self.window else { return }
            let alert = NSAlert()
            alert.messageText = "Delete \u{201C}\(self.titleLabel.stringValue)\u{201D}?"
            alert.informativeText = "It and all of its versions are removed from \(self.link.name)."
            alert.addButton(withTitle: "Delete")
            alert.addButton(withTitle: "Cancel")
            alert.alertStyle = .warning
            alert.beginSheetModal(for: window) { response in
                guard response == .alertFirstButtonReturn else { return }
                MainActor.assumeIsolated {
                    self.link.press({ .artifactEdit(id: $0, project: self.place, artifact: self.artifactID, .delete) }) { [weak self] problem in
                        if let problem { self?.onNotice?(problem) } else { self?.closePressed() }
                    }
                }
            }
        }
        return menu
    }

    @objc private func closePressed() {
        guard let sheet = window, let parent = sheet.sheetParent else { window?.close(); return }
        parent.endSheet(sheet)
    }

    private func cleanup() {
        webView?.stopLoading()
        webView?.configuration.userContentController.removeAllContentRuleLists()
        webView?.removeFromSuperview()
        webView = nil
        handler = nil
    }

    // MARK: Sandboxed navigation

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { return decisionHandler(.cancel) }
        if url.scheme == ArtifactRules.scheme, url.host?.lowercased() == ArtifactRules.host(artifactID, version: handler?.version ?? 1) {
            return decisionHandler(.allow)
        }
        if navigationAction.navigationType == .linkActivated, ArtifactRules.opensOutside(url) {
            onOpenLink?(url)
        }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url, ArtifactRules.opensOutside(url) { onOpenLink?(url) }
        return nil
    }
}

@MainActor
final class RemoteArtifactSchemeHandler: NSObject, WKURLSchemeHandler {
    let artifactID: UUID
    let version: Int
    let place: UUID
    let link: RemoteMachineLink
    let ownOnly: Bool
    private var stopped = Set<ObjectIdentifier>()

    init(artifactID: UUID, version: Int, place: UUID, link: RemoteMachineLink, ownOnly: Bool) {
        self.artifactID = artifactID
        self.version = version
        self.place = place
        self.link = link
        self.ownOnly = ownOnly
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let url = task.request.url ?? URL(string: "about:blank")!
        let key = ObjectIdentifier(task)
        stopped.remove(key)
        if url.host?.lowercased() == ArtifactRules.kit, url.path == "/" + ArtifactRules.kitFile {
            fetch(file: ArtifactRules.kitName, key: key, task: task, url: url)
            return
        }
        guard url.scheme == ArtifactRules.scheme, url.host?.lowercased() == ArtifactRules.host(artifactID, version: version) else {
            return task.didFailWithError(URLError(.resourceUnavailable))
        }
        let path = String(url.path.drop { $0 == "/" })
        guard ArtifactRules.isSafeRelative(path) else {
            return task.didFailWithError(URLError(.noPermissionsToReadFile))
        }
        fetch(file: path, key: key, task: task, url: url)
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        stopped.insert(ObjectIdentifier(task))
    }

    static let maxBytes = 50 * 1024 * 1024

    static func isValidChunk(part: RemoteArtifact.Part, expectedOffset: Int, expectedStamp: String?, currentStamp: String?, maxBytes: Int = maxBytes) -> Bool {
        if let expectedStamp, currentStamp != expectedStamp { return false }
        guard part.total >= 0,
              part.total <= maxBytes,
              part.from == expectedOffset,
              part.data.count <= RemoteWire.maxPartBytes,
              expectedOffset + part.data.count <= part.total else { return false }
        return true
    }

    private func fetch(file: String, key: ObjectIdentifier, task: any WKURLSchemeTask, url: URL) {
        var buffer = Data()
        var stamp: String?
        var mime = "application/octet-stream"
        func next(from offset: Int) {
            let ask = RemoteArtifactAsk(artifactID, part: .init(version: version, file: file, from: offset))
            link.fetchArtifact(ask, in: place) { [weak self] reply in
                guard let self, !self.stopped.remove(key).isSome else { return }
                guard reply.state == .here, let part = reply.part else {
                    task.didFailWithError(URLError(.fileDoesNotExist))
                    return
                }
                guard Self.isValidChunk(part: part, expectedOffset: buffer.count, expectedStamp: stamp, currentStamp: reply.stamp) else {
                    task.didFailWithError(URLError(.dataLengthExceedsMaximum))
                    return
                }
                stamp = reply.stamp
                mime = part.type
                buffer.append(part.data)
                if buffer.count < part.total {
                    guard !part.data.isEmpty else {
                        task.didFailWithError(URLError(.networkConnectionLost))
                        return
                    }
                    next(from: buffer.count)
                    return
                }
                var headers = ArtifactRules.headers(type: mime, bytes: buffer.count)
                if self.ownOnly { headers["Content-Security-Policy"] = ArtifactRules.ownCSP }
                guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) else {
                    task.didFailWithError(URLError(.cannotParseResponse))
                    return
                }
                task.didReceive(response)
                task.didReceive(buffer)
                task.didFinish()
            }
        }
        next(from: 0)
    }
}

private extension Optional {
    var isSome: Bool { self != nil }
}
