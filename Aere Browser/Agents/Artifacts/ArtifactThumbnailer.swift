//
//  ArtifactThumbnailer.swift
//  Aere Browser
//
//  (Agent experience PR C) An artifact's picture on cards: its latest version drawn offscreen in the same sandbox as the
//  viewer, 1200 × 750 scaled to a 480 × 300 PNG, always in light. One at a time, retrying transient failures up to
//  `maxAttempts` times before giving up on that exact `(artifactID, version, sha256)`; cards show the kind's glyph
//  until a fresh picture lands.
//

import AppKit
import WebKit

@MainActor
enum ArtifactThumbnailer {
    static let size = CGSize(width: 1_200, height: 750)
    static let pixels = CGSize(width: 480, height: 300)
    static var limit: Duration = .seconds(12)
    static var maxAttempts = 3
    static var retryDelay: Duration = .seconds(2)
    /// Test seam: overrides launching a `WKWebView` job so retry, stale-clearing, and version-guard logic can be tested deterministically.
    static var jobRunner: ((AereArtifact, AereArtifactVersion, Duration, @escaping @MainActor (Data?) -> Void) -> Void)?

    private static var observer: NSObjectProtocol?
    private static var waiting: [UUID] = []
    /// Attempts made per `(artifactID, version, sha256)` key.
    private static var attempts: [String: Int] = [:]
    /// Earliest time a failed version may be retried.
    private static var retryAfter: [String: Date] = [:]
    private static var runningKey: String?
    private static var isRunning = false
    private static var job: ArtifactThumbnailJob?
    private static var runEpoch = 0

    /// Draws pictures from now on (once per launch, when the artifacts are read).
    static func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: AereArtifacts.changed, object: nil, queue: .main) { note in
            let id = note.object as? UUID
            MainActor.assumeIsolated { look(id) }
        }
    }

    /// Those with a picture from an earlier same-version person edit, and since when nothing changed.
    private static var old: [UUID: Date] = [:]
    /// Artifacts currently holding a previous picture pending refresh (cleared if all retries fail).
    private static var stale = Set<UUID>()
    static var pause: Duration = .seconds(4)

    /// The picture is one of before: it stays until there is a new one, made once nothing changed for `pause`.
    static func isOld(_ id: UUID) {
        let now = Date()
        old[id] = now
        stale.insert(id)
        let epoch = runEpoch
        Task { @MainActor in
            try? await Task.sleep(for: pause)
            guard epoch == runEpoch else { return }
            if old[id] == now { look(id) }
        }
    }

    /// Clears any pending debounced refresh when the thumbnail has already been invalidated on update.
    static func clearOld(_ id: UUID) {
        old[id] = nil
        stale.remove(id)
    }

    static func resetForTests() {
        runEpoch += 1
        job?.cancel()
        job = nil
        isRunning = false
        runningKey = nil
        waiting = []
        attempts = [:]
        retryAfter = [:]
        old = [:]
        stale = []
        jobRunner = nil
        limit = .seconds(12)
        pause = .seconds(4)
        retryDelay = .seconds(2)
        maxAttempts = 3
    }

    private static func key(_ row: AereArtifactVersion) -> String { "\(row.artifactID)|\(row.version)|\(row.sha256)" }

    private static func look(_ id: UUID?) {
        let found = id.map { [$0] } ?? AereArtifacts.all.values.sorted { $0.updatedAt > $1.updatedAt }.map(\.id)
        for id in found where !waiting.contains(id) && needsPicture(id) { waiting.append(id) }
        next()
    }

    private static func needsPicture(_ id: UUID) -> Bool {
        guard let artifact = AereArtifacts.artifact(id), let row = AereArtifacts.version(artifact.latestVersion, of: id) else { return false }
        let k = key(row)
        guard runningKey != k, attempts[k, default: 0] < maxAttempts else { return false }
        if let after = retryAfter[k], Date() < after { return false }
        if let since = old[id] {
            let seconds: Double = pause / Duration.seconds(1) - 0.1  // (a timer may be a moment early)
            return Date().timeIntervalSince(since) >= seconds
        }
        return artifact.thumbnail == nil || stale.contains(id)
    }

    private static func next() {
        guard !isRunning else { return }
        while !waiting.isEmpty {
            let id = waiting.removeFirst()
            guard needsPicture(id), let artifact = AereArtifacts.artifact(id),
                  let row = AereArtifacts.version(artifact.latestVersion, of: id) else { continue }
            let k = key(row)
            let epoch = runEpoch
            attempts[k, default: 0] += 1
            retryAfter[k] = nil
            runningKey = k
            isRunning = true
            old[id] = nil
            let finish: @MainActor (Data?) -> Void = { png in
                guard epoch == runEpoch else { return }
                job = nil
                isRunning = false
                runningKey = nil
                let matchesLatest = AereArtifacts.artifact(id)?.latestVersion == row.version
                    && AereArtifacts.version(row.version, of: id)?.sha256 == row.sha256
                if let png {
                    attempts[k] = nil
                    retryAfter[k] = nil
                    if matchesLatest, old[id] == nil {
                        stale.remove(id)
                        AereArtifacts.setThumbnail(id, png: png)
                    }
                } else if attempts[k, default: 0] < maxAttempts {
                    if matchesLatest {
                        let delay = retryDelay
                        retryAfter[k] = Date().addingTimeInterval(delay / Duration.seconds(1))
                        Task { @MainActor in
                            try? await Task.sleep(for: delay)
                            guard epoch == runEpoch, retryAfter[k] != nil else { return }
                            retryAfter[k] = nil
                            look(id)
                        }
                    }
                } else if matchesLatest, stale.remove(id) != nil, old[id] == nil {
                    // Never keep a stale pre-edit thumbnail forever after all retries fail.
                    AereArtifacts.setThumbnail(id, png: nil)
                }
                look(id)
            }
            if let jobRunner {
                jobRunner(artifact, row, limit, finish)
            } else {
                job = ArtifactThumbnailJob(artifact, row, limit: limit, done: finish)
            }
            return
        }
    }

    /// Only fall back to snapshotting on timeout when navigation finished and either the view already signaled ready
    /// or it does not use Aere's `aereReady` marker contract.
    nonisolated static func shouldSnapshotOnTimeout(didFinishNavigation: Bool, isReady: Bool, hasReadyContract: Bool) -> Bool {
        didFinishNavigation && (isReady || !hasReadyContract)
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
    private var readyTask: Task<Void, Never>?
    private var snapTimer: Task<Void, Never>?
    private var didFinishNavigation = false
    private var isReady = false
    private var hasReadyContract = false
    private var isSnapping = false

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
            guard let self, !Task.isCancelled, self.done != nil else { return }
            if ArtifactThumbnailer.shouldSnapshotOnTimeout(
                didFinishNavigation: self.didFinishNavigation,
                isReady: self.isReady,
                hasReadyContract: self.hasReadyContract
            ) {
                self.snap()
            } else {
                // Treat missed readiness deadline on views with the marker contract as a failed attempt so retries run.
                self.finish(nil)
            }
        }
        ArtifactWebView.load(handler.viewURL, in: view)
    }

    func cancel() {
        done = nil
        timer?.cancel()
        readyTask?.cancel()
        snapTimer?.cancel()
        view.stopLoading()
        view.navigationDelegate = nil
        view.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    private func finish(_ png: Data?) {
        guard let done else { return }
        self.done = nil
        timer?.cancel()
        readyTask?.cancel()
        snapTimer?.cancel()
        view.stopLoading()
        view.navigationDelegate = nil
        view.configuration.userContentController.removeAllScriptMessageHandlers()
        done(png)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        decisionHandler(ArtifactWebView.allows(action, handler: handler) ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        didFinishNavigation = true
        readyTask?.cancel()
        readyTask = Task { @MainActor [weak self] in
            // Aere's own views (including the unified canvas for designs, slides and pages) say when they are drawn.
            try? await Task.sleep(for: .milliseconds(300))
            let probe = "(document.documentElement.dataset.aereReady === '1' ? '1' : '0') + ':' + ((window.aereCanvas || document.getElementById('aere-state') || document.querySelector('script[src$=\"/.aere-canvas.js\"], script[src$=\"/.aere-view.js\"]')) ? '1' : '0')"
            while let self, !Task.isCancelled, self.done != nil, !self.isSnapping {
                let state = (try? await self.view.evaluateJavaScript(probe, in: nil, contentWorld: ArtifactPageWatcher.world)) as? String
                guard !Task.isCancelled, self.done != nil else { return }
                if let state {
                    let parts = state.split(separator: ":")
                    if parts.count == 2 {
                        self.isReady = parts[0] == "1"
                        self.hasReadyContract = parts[1] == "1"
                        if self.isReady || !self.hasReadyContract { break }
                    }
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard let self, !Task.isCancelled, self.done != nil else { return }
            self.snap()
        }
    }

    private func snap() {
        guard done != nil, !isSnapping else { return }
        isSnapping = true
        snapTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self?.finish(nil) }
        }
        view.takeSnapshot(with: nil) { [weak self] image, _ in
            guard let self else { return }
            self.finish(image?.cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap(ArtifactThumbnailer.png))
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { finish(nil) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { finish(nil) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(nil) }
}
