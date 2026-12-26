//
//  ArtifactThumbnailer.swift
//  Aere Browser
//
//  (Agent experience PR C) An artifact's picture on cards: its latest version drawn offscreen in the same sandbox as the
//  viewer, 1200 × 750 scaled to a 480 × 300 PNG, always in light. One at a time, at most 5 s each; a version that fails
//  isn't tried again until Aere restarts, and cards show the kind's glyph.
//

import AppKit
import WebKit

@MainActor
enum ArtifactThumbnailer {
    static let size = CGSize(width: 1_200, height: 750)
    static let pixels = CGSize(width: 480, height: 300)
    static var limit: Duration = .seconds(5)

    private static var observer: NSObjectProtocol?
    private static var waiting: [UUID] = []
    /// "<id>|<version>" that were tried.
    private static var tried = Set<String>()
    private static var job: ArtifactThumbnailJob?

    /// Draws pictures from now on (once per launch, when the artifacts are read).
    static func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: AereArtifacts.changed, object: nil, queue: .main) { note in
            let id = note.object as? UUID
            MainActor.assumeIsolated { look(id) }
        }
    }

    private static func look(_ id: UUID?) {
        let found = id.map { [$0] } ?? AereArtifacts.all.values.sorted { $0.updatedAt > $1.updatedAt }.map(\.id)
        for id in found where !waiting.contains(id) && needsPicture(id) { waiting.append(id) }
        next()
    }

    private static func needsPicture(_ id: UUID) -> Bool {
        guard let artifact = AereArtifacts.artifact(id), artifact.thumbnail == nil else { return false }
        return !tried.contains("\(id)|\(artifact.latestVersion)") && AereArtifacts.version(artifact.latestVersion, of: id) != nil
    }

    private static func next() {
        guard job == nil else { return }
        while !waiting.isEmpty {
            let id = waiting.removeFirst()
            guard needsPicture(id), let artifact = AereArtifacts.artifact(id),
                  let row = AereArtifacts.version(artifact.latestVersion, of: id) else { continue }
            tried.insert("\(id)|\(row.version)")
            job = ArtifactThumbnailJob(artifact, row, limit: limit) { png in
                job = nil
                if let png, AereArtifacts.artifact(id)?.latestVersion == row.version { AereArtifacts.setThumbnail(id, png: png) }
                look(id)
            }
            return
        }
    }

    /// `image` at exactly 480 × 300 pixels.
    nonisolated static func png(_ image: CGImage) -> Data? {
        guard let context = CGContext(data: nil, width: Int(pixels.width), height: Int(pixels.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: pixels))
        return context.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }
}

/// One picture being drawn.
@MainActor
private final class ArtifactThumbnailJob: NSObject, WKNavigationDelegate {
    private let handler: ArtifactSchemeHandler
    private let view: WKWebView
    private var done: ((Data?) -> Void)?
    private var timer: Task<Void, Never>?

    init(_ artifact: AereArtifact, _ row: AereArtifactVersion, limit: Duration, done: @escaping (Data?) -> Void) {
        handler = ArtifactSchemeHandler(artifactID: artifact.id, version: row.version, kind: artifact.kind, entry: row.entry)
        let configuration = ArtifactWebView.configuration(handler)
        view = WKWebView(frame: CGRect(origin: .zero, size: ArtifactThumbnailer.size), configuration: configuration)
        self.done = done
        super.init()
        ArtifactPageErrors.begin(artifact.id, version: row.version)
        let id = artifact.id
        ArtifactPageWatcher.install(in: configuration.userContentController, error: { ArtifactPageErrors.add($0, to: id, version: row.version) })
        view.appearance = NSAppearance(named: .aqua)
        view.navigationDelegate = self
        timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: limit)
            if !Task.isCancelled { self?.finish(nil) }
        }
        ArtifactWebView.load(handler.viewURL, in: view)
    }

    private func finish(_ png: Data?) {
        guard let done else { return }
        self.done = nil
        timer?.cancel()
        view.stopLoading()
        view.navigationDelegate = nil
        view.configuration.userContentController.removeAllScriptMessageHandlers()
        done(png)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        decisionHandler(ArtifactWebView.allows(action, handler: handler) ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor [weak self] in
            // A page gets a moment for its scripts; Aere's own views say when their diagrams are drawn.
            try? await Task.sleep(for: .milliseconds(300))
            while let self, self.done != nil, self.handler.kind != .page {
                let ready = try? await self.view.evaluateJavaScript("document.documentElement.dataset.aereReady ?? ''", in: nil, contentWorld: ArtifactPageWatcher.world)
                if ready as? String == "1" { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            self?.snap()
        }
    }

    private func snap() {
        guard done != nil else { return }
        view.takeSnapshot(with: nil) { [weak self] image, _ in
            guard let self else { return }
            self.finish(image?.cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap(ArtifactThumbnailer.png))
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { finish(nil) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { finish(nil) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(nil) }
}
