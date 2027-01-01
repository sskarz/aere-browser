//
//  ArtifactViewerView+Design.swift
//  Aere Browser
//
//  A design in the artifact viewer (docs/features/designs.md): its canvas, where the person changes it, and Play, where one of its frames
//  is the real page and its links lead to the others. What is picked goes along with the next message to the chat beside it.
//

import AereAgentKit
import AppKit

extension ArtifactViewerView {
    var isDesign: Bool { artifact?.kind.isDesign == true }
    /// Unified pan/zoom canvas: designs, slides, and legacy single-file pages.
    var isCanvas: Bool { artifact?.kind.usesCanvas == true }
    /// The page tells what the person does on it: a design's or page's canvas, or a doc they type in.
    var isTypedIn: Bool { artifact?.kind.isTypedIn == true }
    var isSlides: Bool { artifact?.kind == .slides }

    /// An older version is only looked at; so is one that isn't there yet.
    private var canChange: Bool {
        guard followsLatest, artifact != nil else { return false }
        return isRemote ? remote?.canEditDesigns == true : true
    }

    /// The strip at the bottom where the canvas has its tools (Option C floating palette in Interact; stacked drawing toolbar above it in Edit/Comment).
    var toolsPlace: NSRect? {
        guard surface.canvas != nil, isCanvas else { return nil }  // (A doc has none.)
        let place = surface.frame
        let height: CGFloat = canvasMode == .interact ? 64 : 118
        return NSRect(x: place.minX, y: place.maxY - height, width: place.width, height: height)
    }

    /// What a toast stands at the bottom of: above the canvas's tools.
    var toastPlace: NSRect {
        var place = surface.frame
        if let tools = toolsPlace { place.size.height -= tools.height }
        return place
    }

    func wireCanvas() {
        surface.onCanvas = { [weak self] canvas, message in self?.hear(canvas, message) }
        surface.onCanvasProblem = { [weak self] in self?.browser?.rootView.pageNotice.show($0, kind: .problem) }
        surface.onPlayed = { [weak self] file in
            guard let self, self.playing != nil else { return }
            self.playing = file
            self.refreshBar()
        }
    }

    private func hear(_ canvas: ArtifactCanvas, _ message: [String: Any]) {
        if message["ready"] != nil {
            commentButtonIsOn = false  // (a new canvas has no tool in hand)
            if let text = message["design"] as? String {
                let parsed = ArtifactDesign(reading: Data(text.utf8))
                designPages = parsed.showsPageTabs ? parsed.pages : []
                activeDesignPage = designPages.contains(activeDesignPage ?? "") ? activeDesignPage : designPages.first
                refreshBar()
            }
            return tellCanvas(canvas, isNew: true)
        }
        if let rawMode = message["mode"] as? String, let next = CanvasMode(rawValue: rawMode), next != canvasMode {
            canvasMode = next
            commentButtonIsOn = next == .comment
            refreshModePalette()
        }
        let rawZoom = (message["zoom"] as? NSNumber)?.doubleValue
        let rawPct = (message["zoomPercent"] as? NSNumber)?.intValue
        if rawZoom != nil || rawPct != nil {
            var changed = false
            if let rawZoom, rawZoom.isFinite {
                let clamped = min(4.0, max(0.03, rawZoom))
                if abs(clamped - canvasZoom) > 0.0005 {
                    canvasZoom = clamped
                    if rawPct == nil { canvasZoomPercent = Int((clamped * 100).rounded()) }
                    changed = true
                }
            }
            if let rawPct {
                let clampedPct = min(400, max(3, rawPct))
                if clampedPct != canvasZoomPercent {
                    canvasZoomPercent = clampedPct
                    changed = true
                }
            }
            if changed { refreshModePalette() }
        }
        if let nextPage = message["page"] as? String, designPages.contains(nextPage), nextPage != activeDesignPage {
            activeDesignPage = nextPage
            pageTabsView.show(pages: designPages, active: activeDesignPage)
        }
        if message.keys.contains("picked"), let artifact {
            let part = AgentPanePickedPart(message["picked"], of: artifact)
            pickedFrame = !isCanvas ? nil : part?.file.map { ($0, part?.frame ?? $0) }
            return offer(part, canvas)
        }
        if let tool = message["tool"] as? String { commentButtonIsOn = tool == "comment" }
        if message["escape"] != nil, place == .besideChat { onClose?() }
        if let play = message["play"] as? [String: Any], let id = play["frame"] as? String { startPlay(frame: id) }
        guard let artifact else { return }
        if let comment = message["comment"] as? [String: Any] { return hear(comment: comment, on: artifact) }
        if let ask = message["ask"] as? [String: Any] {
            let part = AgentPanePickedPart(ask, of: artifact)
            if let text = ask["text"] as? String { say(text, about: part) } else {
                offer(part, canvas)
                if let browser, browser.hasAgentPaneController { browser.agentPaneController.focusLastComposer() }
            }
        }
        if let fix = message["fix"] as? [String: Any], let problem = fix["problem"] as? String {
            let frame = AgentPanePickedPart(["name": fix["name"] ?? "", "frameName": fix["name"] ?? "", "file": fix["file"] ?? ""], of: artifact)
            say("Fix this \(isSlides ? "slide" : "frame"): \(AgentAttentionCaption.singleLine(problem, limit: 300)).", about: frame)
        }
    }

    /// What the app knows and the canvas shows.
    private func tellCanvas(_ canvas: ArtifactCanvas, isNew: Bool) {
        isDrawingShown = isBeingDrawn
        var state: [String: Any] = ["isWorking": isDrawingShown]
        if isNew {
            state["canEdit"] = canChange
            state["isStill"] = false
            state["hostModeBar"] = !isSlides
            state["mode"] = canvasMode.rawValue
            if let activeDesignPage { state["page"] = activeDesignPage }
            state["comments"] = toldComments()
            if let view = surface.carried as? [String: Any] { state.merge(["view": view, "pick": view["pick"] ?? NSNull(), "isTheirs": true]) { $1 } }
        }
        canvas.call("aereCanvas.load(state)", ["state": state])
    }

    func setCanvasMode(_ mode: CanvasMode) {
        if playing != nil {
            canvasMode = mode
            modeToggle.mode = mode
            endPlay()
            return
        }
        canvasMode = mode
        modeToggle.mode = mode
        commentButtonIsOn = mode == .comment
        surface.canvas?.call("aereCanvas.setMode(mode)", ["mode": mode.rawValue])
        refreshBar()
    }

    func selectDesignPage(_ page: String) {
        guard designPages.contains(page) else { return }
        activeDesignPage = page
        pageTabsView.show(pages: designPages, active: page)
        surface.canvas?.call("aereCanvas.setPage(page)", ["page": page])
    }

    private func toldComments() -> [Any] {
        guard let artifactID else { return [] }
        if let remote {
            return (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(remote.designComments(of: artifactID)))) as? [Any] ?? []
        }
        return ArtifactDesignComments.told(artifactID)
    }

    /// Its agent is at it in this very turn: a frame without its page is being drawn, not broken.
    private var isBeingDrawn: Bool {
        guard followsLatest, let artifact else { return false }
        if let remote { return remote.isBeingDrawn(artifact.id) }
        return ArtifactDesignEdits.isBeingDrawn(artifact)
    }

    func refreshCanvas() {
        guard let canvas = surface.canvas, canvas.isReady, isBeingDrawn != isDrawingShown else { return }
        tellCanvas(canvas, isNew: false)
    }

    // MARK: What is picked

    private func offer(_ part: AgentPanePickedPart?, _ canvas: ArtifactCanvas) {
        guard let browser, browser.hasAgentPaneController, window != nil else { return }
        browser.agentPaneController.offerPart(canChange ? part : nil) { [weak canvas] in canvas?.call("aereCanvas.dropPick()") }
    }

    /// The design isn't on screen any more: nothing of it goes with a message.
    func withdrawPart() {
        pickedFrame = nil
        guard isTypedIn, let browser, browser.hasAgentPaneController else { return }
        browser.agentPaneController.offerPart(nil)
    }

    /// The person's words, sent from the design to the chat beside it.
    private func say(_ text: String, about part: AgentPanePickedPart?) {
        if let remote, let remotePlace, let artifact {
            let remotePart = part.map { RemoteDesignPart(name: $0.name, frame: $0.frame, frameName: $0.frame, file: $0.file, kind: $0.kind, words: $0.words, selector: $0.selector) }
            Task { @MainActor [weak self] in
                if let why = await remote.sendDesignAction(artifact.id, .say(text, about: remotePart), in: remotePlace) {
                    self?.onRemoteNotice?(why, .problem)
                }
            }
            return
        }
        guard let browser, let artifact else { return }
        let pane = browser.agentPaneController
        Task { @MainActor [weak browser] in
            if let why = await ArtifactCommentSending.say(text, about: part, of: artifact, pane: pane) { browser?.rootView.pageNotice.show(why, kind: .problem) }
        }
    }

    // MARK: Comments

    private func hear(comment: [String: Any], on artifact: AereArtifact) {
        func id(_ key: String) -> UUID? { (comment[key] as? String).flatMap(UUID.init(uuidString:)) }
        if let remote, let remotePlace {
            if let done = id("resolve") {
                Task { @MainActor [weak self] in
                    if let why = await remote.sendDesignAction(artifact.id, .resolveComment(done), in: remotePlace) {
                        self?.onRemoteNotice?(why, .problem)
                    }
                }
                return
            }
            if let again = id("send") {
                Task { @MainActor [weak self] in
                    if let why = await remote.sendDesignAction(artifact.id, .sendComment(again), in: remotePlace) {
                        self?.onRemoteNotice?(why, .problem)
                    }
                }
                return
            }
            guard let place = ArtifactDesignPlace(comment), let text = comment["text"] as? String else { return }
            let part = RemoteDesignPart(name: place.name, frame: place.frame, frameName: place.frameName, file: place.file, kind: place.kind, words: place.words, selector: place.selector, at: place.at, on: place.on)
            Task { @MainActor [weak self] in
                if let why = await remote.sendDesignAction(artifact.id, .comment(text, part), in: remotePlace) {
                    self?.onRemoteNotice?(why, .problem)
                }
            }
            return
        }
        if let done = id("resolve") { return comments.resolve(done) }
        guard let browser else { return }
        guard !browser.isIncognito else { return browser.rootView.pageNotice.show("Agents aren’t available in private windows.", kind: .problem) }
        if let again = id("send") {
            Task { @MainActor [weak browser] in
                await ArtifactComments.load(artifact.id)?.value
                guard ArtifactComments.isReady(artifact.id) else {
                    browser?.rootView.pageNotice.show(ArtifactComments.notReadyMessage, kind: .problem)
                    return
                }
                guard let browser else { return }
                ArtifactDesignComments.send(again, of: artifact, pane: browser.agentPaneController)
            }
            return
        }
        guard let place = ArtifactDesignPlace(comment), let text = comment["text"] as? String, let version else { return }
        Task { @MainActor [weak self, weak browser] in
            switch await ArtifactDesignComments.addLoaded(place, text, to: artifact, version: version) {
            case .added(let added):
                if self?.artifactID == artifact.id {
                    self?.surface.canvas?.call("aereCanvas.openComment(id)", ["id": added.id.uuidString])
                }
                if let browser { ArtifactDesignComments.send(added.id, of: artifact, pane: browser.agentPaneController) }
            case .full:
                browser?.rootView.pageNotice.show("A design holds \(ArtifactComments.most) comments at most. Resolve some first.", kind: .problem)
            case .empty:
                break
            case .notLoaded:
                browser?.rootView.pageNotice.show(ArtifactComments.notReadyMessage, kind: .problem)
            }
        }
    }

    /// The canvas shows them as pins.
    func tellComments() {
        refreshModePalette()
        guard let canvas = surface.canvas, canvas.isReady, artifactID != nil else { return }
        canvas.call("aereCanvas.comments(list)", ["list": toldComments()])
    }

    // MARK: Play

    @objc func playPressed() {
        if playing != nil { return endPlay() }
        guard let canvas = surface.canvas else { return }
        if isSlides { return canvas.call("return aereCanvas.view().slide ?? ''") { [weak self] in self?.startPlay(frame: $0 as? String ?? "") } }
        canvas.call("const pick = aereCanvas.view().pick; return pick && ['frame', 'thing'].includes(pick.kind) ? pick.id : ''") { [weak self] found in
            self?.startPlay(frame: found as? String ?? "")
        }
    }

    /// Plays from a frame (its id; one that isn't there: the first, or the entry HTML for a legacy `.page`).
    func startPlay(frame id: String) {
        guard let artifactID, let version, playing == nil, let canvas = surface.canvas else { return }
        let storage = AereArtifacts.storage
        let entry = shownVersion?.entry ?? "index.html"
        let kind = artifact?.kind ?? .design
        // (What was changed a moment ago is saved first.)
        canvas.saved { [weak self] in
            Task { @MainActor in
                guard let self, self.artifactID == artifactID, self.playing == nil else { return }
                let number = self.followsLatest ? self.artifact?.latestVersion ?? version : version
                let design: ArtifactDesign
                if let remote = self.remote, let place = self.remotePlace {
                    if let loaded = await remote.fetchDesignState(artifactID, version: number, kind: kind, entry: entry, in: place) {
                        design = ArtifactDesign(reading: Data(loaded.state.design.utf8))
                    } else {
                        design = ArtifactDesign()
                    }
                } else {
                    design = await Task.detached {
                        if let raw = ArtifactFiles.data(artifactID, version: number, file: ArtifactDesign.file, storage: storage) {
                            return ArtifactDesign(reading: raw)
                        }
                        if kind == .page, let pageData = ArtifactFiles.data(artifactID, version: number, file: entry, storage: storage) {
                            let wrapped = ArtifactDesign.files(forPage: [entry: pageData], entry: entry)
                            return ArtifactDesign(reading: wrapped[ArtifactDesign.file])
                        }
                        return ArtifactDesign()
                    }.value
                }
                let fallback = kind == .page ? ArtifactDesign.Frame(id: "page", name: "Page", file: entry, width: 1_280, x: 0, y: 0, height: nil) : nil
                guard self.artifactID == artifactID, self.playing == nil,
                      let frame = design.frames.first(where: { $0.id == id }) ?? design.frames.first ?? fallback else { return }
                self.withdrawPart()
                if self.isSlides, !self.isRemote {
                    return ArtifactPresenter.start(artifactID, version: number, files: design.frames.map(\.file), at: frame.file, over: self.window) { [weak self] file in
                        guard let self, self.artifactID == artifactID, let last = design.frames.first(where: { $0.file == file }) else { return }
                        self.surface.canvas?.call("aereCanvas.load({ view: { ...aereCanvas.view(), slide, isFitted: true } })", ["slide": last.id])
                    }
                }
                self.playing = frame.file
                self.setPageWidth(PageWidth.allCases.last { CGFloat(frame.width) <= $0.rawValue })
                self.present(number, keepingScroll: true)
                self.refreshBar()
            }
        }
    }

    func endPlay() {
        guard playing != nil else { return }
        playing = nil
        setPageWidth(nil)
        reload()
        refreshBar()
    }
}
