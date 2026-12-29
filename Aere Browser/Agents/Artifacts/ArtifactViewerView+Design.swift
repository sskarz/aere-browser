//
//  ArtifactViewerView+Design.swift
//  Aere Browser
//
//  A design in the artifact viewer (docs/features/designs.md): its canvas, where the person changes it, and Play, where one of its frames
//  is the real page and its links lead to the others. What is picked goes along with the next message to the chat beside it.
//

import AppKit

extension ArtifactViewerView {
    var isDesign: Bool { artifact?.kind == .design }

    /// An older version is only looked at; so is one that isn't there yet.
    private var canChange: Bool { followsLatest && artifact != nil }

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
        if message["ready"] != nil { return tellCanvas(canvas, isNew: true) }
        if message.keys.contains("picked"), let artifact {
            let part = AgentPanePickedPart(message["picked"], of: artifact)
            pickedFrame = part?.file.map { ($0, part?.frame ?? $0) }
            return offer(part, canvas)
        }
        if let tool = message["tool"] as? String { commentButtonIsOn = tool == "comment" }
        if message["escape"] != nil, place == .besideChat { onClose?() }
        if let play = message["play"] as? [String: Any], let id = play["frame"] as? String { startPlay(frame: id) }
        guard let artifact else { return }
        if let ask = message["ask"] as? [String: Any] {
            let part = AgentPanePickedPart(ask, of: artifact)
            if let text = ask["text"] as? String { say(text, about: part) } else {
                offer(part, canvas)
                if let browser, browser.hasAgentPaneController { browser.agentPaneController.focusLastComposer() }
            }
        }
        if message["askDials"] != nil { say("Add dials to \(artifact.handle), for what I would want to try in it.", about: nil) }
        if let fix = message["fix"] as? [String: Any], let problem = fix["problem"] as? String {
            let frame = AgentPanePickedPart(["name": fix["name"] ?? "", "frameName": fix["name"] ?? "", "file": fix["file"] ?? ""], of: artifact)
            say("Fix this frame: \(AgentAttentionCaption.singleLine(problem, limit: 300)).", about: frame)
        }
    }

    /// What the app knows and the canvas shows.
    private func tellCanvas(_ canvas: ArtifactCanvas, isNew: Bool) {
        isDrawingShown = isBeingDrawn
        var state: [String: Any] = ["isWorking": isDrawingShown]
        if isNew {
            state["canEdit"] = canChange
            state["isStill"] = false
            if let view = surface.carried as? [String: Any] { state.merge(["view": view, "pick": view["pick"] ?? NSNull(), "isTheirs": true]) { $1 } }
        }
        canvas.call("aereCanvas.load(state)", ["state": state])
        if isNew, let project = artifact?.projectID {
            Task { @MainActor [weak canvas] in
                let colours = await HouseStyle.colours(of: project)
                if !colours.isEmpty { canvas?.call("aereCanvas.load({ colours })", ["colours": colours]) }
            }
        }
    }

    /// Its agent is at it in this very turn: a frame without its page is being drawn, not broken.
    private var isBeingDrawn: Bool {
        guard followsLatest, let artifact, let chat = ProjectSpaces.allChats.first(where: { $0.projectKey == artifact.chatKey }), chat.isBusy else { return false }
        return ArtifactDesignEdits.version(of: artifact, in: artifact.chatKey, turn: chat.turnStartedAt) == artifact.latestVersion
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
        guard isDesign, let browser, browser.hasAgentPaneController else { return }
        browser.agentPaneController.offerPart(nil)
    }

    /// The person's words, sent from the design to the chat beside it.
    private func say(_ text: String, about part: AgentPanePickedPart?) {
        guard let browser, let artifact else { return }
        if browser.hasAgentPaneController, browser.agentPaneController.say(text, about: part, of: artifact) { return }
        browser.rootView.pageNotice.show("Open the design’s chat first.", kind: .info)
    }

    // MARK: Play

    @objc func playPressed() {
        if playing != nil { return endPlay() }
        guard let canvas = surface.canvas else { return }
        canvas.call("const pick = aereCanvas.view().pick; return pick && ['frame', 'thing'].includes(pick.kind) ? pick.id : ''") { [weak self] found in
            self?.startPlay(frame: found as? String ?? "")
        }
    }

    /// Plays from a frame (its id; one that isn't there: the first).
    func startPlay(frame id: String) {
        guard let artifactID, let version, playing == nil, let canvas = surface.canvas else { return }
        let storage = AereArtifacts.storage
        // (What was changed a moment ago is saved first.)
        canvas.saved { [weak self] in
            Task { @MainActor in
                guard let self, self.artifactID == artifactID, self.playing == nil else { return }
                let number = self.followsLatest ? self.artifact?.latestVersion ?? version : version
                let design = await Task.detached { ArtifactDesign(reading: ArtifactFiles.data(artifactID, version: number, file: ArtifactDesign.file, storage: storage)) }.value
                guard self.artifactID == artifactID, self.playing == nil,
                      let frame = design.frames.first(where: { $0.id == id }) ?? design.frames.first else { return }
                self.withdrawPart()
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
