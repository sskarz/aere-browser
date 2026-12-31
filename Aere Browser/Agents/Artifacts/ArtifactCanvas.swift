//
//  ArtifactCanvas.swift
//  Aere Browser
//
//  One design's canvas on screen (docs/features/designs.md): the page in Canvas/, what the person changes there, saved one after the other
//  (`ArtifactDesignEdits`), and what is stored now, shown in it. The canvas is Aere's own page and no script of a design's runs in it, so
//  its messages come from the person; they are read as strictly as if they didn't.
//
//  A doc's page (Canvas/doc.js) talks the same way: its Markdown stands where a design has its design.json, and there are no files.
//

import AereAgentKit
import WebKit

@MainActor
final class ArtifactCanvas {
    let artifactID: UUID
    let view: WKWebView
    /// The version its address names: the design's pictures come from there.
    let served: Int
    /// The artifact's entry file (needed when synthesizing a legacy `.page` onto the canvas).
    let entry: String
    /// Set when backing a remote Mac's artifact instead of local `AereArtifacts`.
    let remote: RemoteArtifactStore?
    let remotePlace: UUID?
    let remoteKind: ArtifactKind?
    /// Whether the canvas began and hears calls.
    private(set) var isReady = false
    /// Everything it says but changes, which are saved here.
    var heard: (([String: Any]) -> Void)?
    /// Why a change couldn't be saved. It goes with the next one.
    var onProblem: ((String) -> Void)?

    /// The sha of the stored version it shows, and its design.json.
    private(set) var known: String
    private var base: Data?
    /// How often it was given another state.
    private var loads = 0
    private var shows = 0
    /// What is stored now isn't on it: the person was in the middle of something, or it didn't take it.
    private var isBehind = false
    private var misses = 0
    /// Runs when the person is done with what they are in the middle of.
    private var onFree: (() -> Void)?

    private struct Waiting {
        var change: ArtifactDesign.Change
        var steps: Int
        var base: Data?
        var load: Int
    }

    private var waiting: Waiting?
    private var isSaving = false

    init(_ row: AereArtifactVersion, view: WKWebView, remote: RemoteArtifactStore? = nil, remotePlace: UUID? = nil, remoteKind: ArtifactKind? = nil) {
        artifactID = row.artifactID
        served = row.version
        entry = row.entry
        self.remote = remote
        self.remotePlace = remotePlace
        self.remoteKind = remoteKind
        known = row.sha256
        self.view = view
        Self.all.add(self)
    }

    private static let all = NSHashTable<ArtifactCanvas>.weakObjects()

    /// Before Aere quits: what is still being typed, or was changed a moment ago, is stored first. False: no design is on screen, and
    /// `done` isn't called.
    static func saveAllForQuit(done: @escaping @MainActor () -> Void) -> Bool {
        let open = all.allObjects.filter(\.isReady)
        var left = open.count
        for canvas in open {
            canvas.saved {  // (within a few seconds, also when its page hangs: `call`)
                left -= 1
                if left == 0 { done() }
            }
        }
        return !open.isEmpty
    }

    // MARK: From the canvas

    func hear(_ told: [String: Any]) {
        let kind = remoteKind ?? AereArtifacts.artifact(artifactID)?.kind
        let message = kind?.usesCanvas == true ? told : RemoteDocMessages.only(told)
        if let changed = message["changed"] as? [String: Any] { return take(changed) }
        if message["free"] != nil {
            if let then = onFree {
                onFree = nil
                saved(then)
            }
            return catchUp()
        }
        if message["ready"] != nil {
            isReady = true
            base = (message["design"] as? String).map { Data($0.utf8) }
        }
        heard?(message)
    }

    private func take(_ changed: [String: Any]) {
        guard let text = changed["design"] as? String, let told = changed["files"] as? [String: Any] else { return }
        var files: [String: Data?] = [:]
        for (file, page) in told where ArtifactDesign.isFile(file) {
            if let page = page as? String { files.updateValue(Data(page.utf8), forKey: file) } else if page is NSNull { files.updateValue(nil, forKey: file) }
        }
        let next = Waiting(change: .init(design: Data(text.utf8), files: files), steps: (changed["steps"] as? NSNumber)?.intValue ?? 1, base: base, load: loads)
        base = next.change.design
        waiting = waiting.map { Self.join($0, next) } ?? next
        save()
    }

    /// Two changes, one after the other, as one.
    private static func join(_ first: Waiting, _ next: Waiting) -> Waiting {
        var both = next
        both.change.files = first.change.files.merging(next.change.files) { $1 }
        both.steps += first.steps
        both.base = first.base
        // (Made on what was shown before: it isn't what the canvas shows now.)
        both.load = min(first.load, next.load)
        return both
    }

    /// One at a time. (The canvas stays until all is saved, also when it is closed meanwhile.)
    private func save() {
        guard !isSaving, let next = waiting else { return }
        waiting = nil
        isSaving = true
        Task { @MainActor in
            var goesOn = true
            let isShown = next.load == loads
            if let remote, let remotePlace {
                if let problem = await remote.saveDesignChange(artifactID, next.change, steps: next.steps, base: next.base, known: isShown ? known : "", in: remotePlace) {
                    goesOn = waiting != nil
                    waiting = waiting.map { Self.join(next, $0) } ?? next
                    onProblem?(problem)
                } else if next.load == loads, let latest = remote.versionModels(of: artifactID).last {
                    known = latest.sha256
                }
            } else {
                do {
                    let (row, isAlone) = try await ArtifactDesignEdits.save(artifactID, next.change, steps: next.steps, base: next.base, known: isShown ? known : "", from: self)
                    if isAlone, next.load == loads { known = row.sha256 }
                } catch {
                    goesOn = waiting != nil
                    waiting = waiting.map { Self.join(next, $0) } ?? next
                    onProblem?((error as? ArtifactRefusal)?.text ?? error.localizedDescription)
                }
            }
            isSaving = false
            if goesOn { save() }
            catchUp()
        }
    }

    // MARK: To the canvas

    /// Runs `script` in the canvas with `arguments`; `then` hears what came of it, or nil after `limit`.
    func call(_ script: String, _ arguments: [String: Any] = [:], limit: Duration = .seconds(1), then: ((Any?) -> Void)? = nil) {
        guard let then else {
            return view.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page, completionHandler: nil)
        }
        var isDone = false
        let finish: (Any?) -> Void = { found in
            guard !isDone else { return }
            isDone = true
            then(found)
        }
        view.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { finish(try? $0.get()) }
        Task { @MainActor in
            try? await Task.sleep(for: limit)
            finish(nil)
        }
    }

    /// ⌘+ (1), ⌘− (−1); ⌘0 (0) shows all of it. The canvas says its percentage itself.
    func stepZoom(_ direction: Int) {
        call(direction == 0 ? "aereCanvas.fit()" : direction > 0 ? "aereCanvas.zoom(1.25)" : "aereCanvas.zoom(0.8)")
    }

    /// What was changed here is stored now, as `row`, and nothing else is.
    func adopt(_ row: AereArtifactVersion) { known = row.sha256 }

    /// Shows what is stored now under the number it shows already: nothing flashes, and what is picked stays picked.
    func show(_ row: AereArtifactVersion) {
        shows += 1
        guard row.sha256 != known else { return }
        let mine = shows
        let (id, storage) = (artifactID, AereArtifacts.storage)
        Task { @MainActor in
            let kind = remoteKind ?? AereArtifacts.artifact(id)?.kind ?? .design
            let isDoc = kind == .doc
            let told: [String: Any]
            let newBase: Data?
            if let remote, let remotePlace {
                guard let loaded = await remote.fetchDesignState(id, version: row.version, kind: kind, entry: row.entry, in: remotePlace) else { return }
                guard mine == shows else { return }
                told = isDoc ? ["html": loaded.state.html ?? "", "design": loaded.state.design] : ["files": loaded.state.files, "design": loaded.state.design]
                newBase = Data(loaded.state.design.utf8)
            } else {
                let (files, doc) = await Task.detached(priority: .userInitiated) { () -> ([String: Data], String) in
                    guard isDoc else {
                        let raw = ArtifactFiles.design(of: id, version: row.version, storage: storage)
                        return (kind == .page ? ArtifactDesign.files(forPage: raw, entry: row.entry) : raw, "")
                    }
                    let text = ArtifactFiles.data(id, version: row.version, file: row.entry, storage: storage)
                    return (text.map { [ArtifactDesign.file: $0] } ?? [:], text.map { ArtifactRender.docHTML(String(decoding: $0, as: UTF8.self)) } ?? "")
                }.value
                guard mine == shows, !files.isEmpty else { return }
                let state = ArtifactRender.CanvasState(files)
                told = isDoc ? ["html": doc, "design": state.design] : ["files": state.files, "design": state.design]
                newBase = files[ArtifactDesign.file]
            }
            call("return aereCanvas.load(state)", ["state": told], limit: .seconds(5)) { [self] isShown in
                guard isShown as? Bool == true else {
                    isBehind = true
                    // (False: `free` follows. No answer: once or twice more.)
                    if isShown == nil, misses < 2 {
                        misses += 1
                        catchUp()
                    }
                    return
                }
                misses = 0
                loads += 1
                base = newBase
                known = row.sha256
            }
        }
    }

    /// What is stored now under its number, once all that was changed here is.
    private func catchUp() {
        guard isBehind, !isSaving, waiting == nil else { return }
        if let remote {
            guard remote.artifactModel(artifactID)?.latestVersion == served, let row = remote.versionModel(served, of: artifactID) else { return }
            isBehind = false
            return show(row)
        }
        guard let artifact = AereArtifacts.artifact(artifactID), artifact.latestVersion == served,
              let row = AereArtifacts.version(served, of: artifactID) else { return }
        isBehind = false
        show(row)
    }

    /// Runs `then` now, or when the person is done with what they are in the middle of (they type, or hold something).
    func whenFree(_ then: @escaping () -> Void) {
        call("return aereCanvas.waits()") { [self] waits in
            if waits as? Bool == true { onFree = then } else { then() }
        }
    }

    /// Runs `then` once all that was changed is stored (or can't be).
    func saved(_ then: @escaping () -> Void) {
        call("aereCanvas.flush()") { [self] _ in
            save()  // (one that couldn't be stored, once more)
            Task { @MainActor in
                for _ in 0..<100 where isSaving { try? await Task.sleep(for: .milliseconds(30)) }
                then()
            }
        }
    }

    /// It goes: `then` runs once it has told what was changed last.
    func leave(_ then: @escaping () -> Void) {
        call("aereCanvas.flush()") { [self] _ in
            save()
            then()
        }
    }
}
