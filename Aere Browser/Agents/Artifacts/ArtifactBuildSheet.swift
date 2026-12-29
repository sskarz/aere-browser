//
//  ArtifactBuildSheet.swift
//  Aere Browser
//
//  "Build This…" (docs/features/designs.md, `aere.artifactBuild`): a coding thread gets a design's frames. The sheet asks which frames
//  (`.frame.<n>`, all of them or the one that is picked), into which project (`.into`; the design's own is chosen) and with which agent
//  (`.agent`, the project's own for threads). A design goes along into another project as a copy, since a project's agents read only
//  that project's artifacts. A design outside projects can also be built in its own chat, by the agent there.
//

import AereAgentKit
import AppKit

/// What was picked in the sheet.
struct ArtifactBuildChoice: Equatable {
    var frames: [ArtifactDesign.Frame]
    /// Nil: in the design's own chat.
    var project: UUID?
    var agent: AgentPaneAgentKind?

    /// The first message of the thread that builds it.
    static func task(_ artifact: AereArtifact, version: Int, frames: [ArtifactDesign.Frame], isAll: Bool) -> String {
        let title = ArtifactCommentAnchor.pageText(artifact.title, limit: ArtifactLimits.titleCharacters)
        let names = frames.map { "“\(ArtifactCommentAnchor.pageText($0.name, limit: 80))” (“\(ArtifactCommentAnchor.pageText($0.file, limit: 200))”)" }.joined(separator: ", ")
        return "Build the design \(artifact.handle) · “\(title)” (v\(version)) for real in this project: "
            + (isAll ? "all its frames, " : frames.count == 1 ? "the frame " : "the frames ") + names
            + ". Read each with read_artifact, and look at it with picture. Follow it closely, with what the project already uses."
    }
}

@MainActor
final class ArtifactBuildSheetController: NSObject {
    let content: ArtifactBuildSheetView
    private var panel: NSPanel?
    private var done: ((ArtifactBuildChoice?) -> Void)?

    init(_ content: ArtifactBuildSheetView) {
        self.content = content
        super.init()
        content.onDone = { [weak self] in self?.finish($0) }
    }

    func begin(in window: NSWindow, done: @escaping (ArtifactBuildChoice?) -> Void) {
        self.done = done
        let size = NSSize(width: ArtifactBuildSheetView.width, height: content.height)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .docModalWindow], backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.contentView = content
        panel.isReleasedWhenClosed = false
        self.panel = panel
        window.beginSheet(panel)
        panel.makeFirstResponder(content.startButton)
    }

    private func finish(_ choice: ArtifactBuildChoice?) {
        if let panel, let parent = panel.sheetParent { parent.endSheet(panel) }
        panel = nil
        let done = done
        self.done = nil
        done?(choice)
    }
}

final class ArtifactBuildSheetView: FlippedDrawnView {
    var onDone: ((ArtifactBuildChoice?) -> Void)?

    private let frames: [ArtifactDesign.Frame]
    private let projects: [AereProject]
    private let agents: [AgentPaneAgentKind]
    /// The design's own chat can build it (it is outside projects).
    private let hasChat: Bool
    private(set) var project: UUID?
    private let titleLabel = ScribbleLabels.body("Build this", size: 19, swatch: .ink, weight: .bold)
    private let framesLabel = ProjectSectionView.smallCaps("FRAMES")
    private let intoLabel = ProjectSectionView.smallCaps("INTO")
    private let withLabel = ProjectSectionView.smallCaps("WITH")
    private let scroll = NSScrollView()
    let boxes: [NSButton]
    let intoButton = NSPopUpButton(frame: .zero, pullsDown: false)
    let agentChip = ProjectAgentChip(frame: .zero)
    let cancelButton = ScribbleNSButton.make("Cancel", identifier: "aere.artifactBuild.cancel", target: nil, action: nil)
    let startButton = ScribbleNSButton.make("Start", identifier: "aere.artifactBuild.start", style: .primary, target: nil, action: nil)

    static let width: CGFloat = 440
    private static let pad: CGFloat = 24, row: CGFloat = 24

    /// `picked`: the file of the frame that is picked on the canvas (nil: all).
    init(frames: [ArtifactDesign.Frame], picked: String?, projects: [AereProject], project: UUID?, hasChat: Bool, agents: [AgentPaneAgentKind]) {
        (self.frames, self.projects, self.agents, self.hasChat) = (frames, projects, agents, hasChat)
        let only = frames.contains { $0.file == picked } ? picked : nil
        boxes = frames.enumerated().map { index, frame in
            let box = NSButton(checkboxWithTitle: frame.name, target: nil, action: nil)
            box.font = AereTheme.nsBodyFont(size: 13)
            box.lineBreakMode = .byTruncatingTail
            box.state = only == nil || only == frame.file ? .on : .off
            ScribbleLabels.identify(box, "aere.artifactBuild.frame.\(index)", label: frame.name)
            return box
        }
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 380))
        ScribbleLabels.identify(self, "aere.artifactBuild", label: "Build this")
        let list = FlippedDrawnView(frame: .zero)
        for (index, box) in boxes.enumerated() {
            box.target = self
            box.action = #selector(framesChanged)
            box.frame = NSRect(x: 0, y: CGFloat(index) * Self.row, width: Self.width - 2 * Self.pad - 16, height: 20)
            list.addSubview(box)
        }
        list.frame = NSRect(x: 0, y: 0, width: Self.width - 2 * Self.pad - 16, height: CGFloat(boxes.count) * Self.row)
        scroll.documentView = list
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        intoButton.font = AereTheme.nsBodyFont(size: 13)
        intoButton.menu?.autoenablesItems = false
        if hasChat { intoButton.addItem(withTitle: "This chat") }
        // (By hand: two projects may have the same name.)
        for project in projects { intoButton.menu?.addItem(NSMenuItem(title: project.name, action: nil, keyEquivalent: "")) }
        ScribbleLabels.identify(intoButton, "aere.artifactBuild.into", label: "Into")
        intoButton.target = self
        intoButton.action = #selector(intoChanged)
        let first = project.flatMap { id in projects.firstIndex { $0.id == id } }
        intoButton.selectItem(at: first.map { $0 + (hasChat ? 1 : 0) } ?? 0)
        agentChip.agents = { agents }
        agentChip.onChoose = { [weak self] in self?.agentChip.show($0); self?.refresh() }
        ScribbleLabels.identify(agentChip, "aere.artifactBuild.agent", label: "Agent")
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed)
        cancelButton.keyEquivalent = "\u{1b}"
        startButton.target = self
        startButton.action = #selector(startPressed)
        startButton.keyEquivalent = "\r"
        [titleLabel, framesLabel, scroll, intoLabel, intoButton, withLabel, agentChip, cancelButton, startButton].forEach(addSubview)
        intoChanged()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var picked: [ArtifactDesign.Frame] { zip(frames, boxes).filter { $1.state == .on }.map(\.0) }

    @objc private func framesChanged() { refresh() }

    /// Another project has its own agent for threads.
    @objc private func intoChanged() {
        let index = intoButton.indexOfSelectedItem - (hasChat ? 1 : 0)
        let chosen = projects.indices.contains(index) ? projects[index] : nil
        project = chosen?.id
        if let chosen {
            let own = ProjectModels.threadAgent(of: chosen) ?? AgentPaneLastAgent.load()
            agentChip.show(own.flatMap { agents.contains($0) ? $0 : nil } ?? agents.first)
        }
        refresh()
    }

    func choose(into index: Int) {
        intoButton.selectItem(at: index)
        intoChanged()
    }

    private func refresh() {
        // In its own chat, the agent is the chat's.
        withLabel.isHidden = project == nil
        agentChip.isHidden = project == nil
        startButton.isEnabled = !picked.isEmpty && (project == nil ? hasChat : agentChip.kind != nil)
        needsLayout = true
    }

    @objc private func cancelPressed() { onDone?(nil) }
    @objc private func startPressed() {
        guard startButton.isEnabled else { return }
        onDone?(ArtifactBuildChoice(frames: picked, project: project, agent: project == nil ? nil : agentChip.kind))
    }

    private var listHeight: CGFloat { min(8, CGFloat(boxes.count)) * Self.row }
    var height: CGFloat { Self.pad + 42 + 22 + listHeight + 16 + 22 + 28 + 18 + 22 + 28 + 26 + 32 + AereTheme.shadowOffset + Self.pad - 4 }

    override func layout() {
        super.layout()
        let pad = Self.pad, inner = bounds.width - 2 * pad
        var y = pad
        titleLabel.frame = NSRect(x: pad, y: y, width: inner, height: 26)
        y += 42
        framesLabel.frame = NSRect(x: pad, y: y, width: inner, height: 14)
        y += 22
        scroll.frame = NSRect(x: pad, y: y, width: inner, height: listHeight)
        y += listHeight + 16
        intoLabel.frame = NSRect(x: pad, y: y, width: inner, height: 14)
        y += 22
        intoButton.frame = NSRect(x: pad - 2, y: y, width: inner + 4, height: 28)
        y += 28 + 18
        withLabel.frame = NSRect(x: pad, y: y, width: inner, height: 14)
        y += 22
        agentChip.frame = NSRect(x: pad - 2, y: y, width: min(inner, agentChip.preferredWidth), height: 28)
        let high: CGFloat = 32 + AereTheme.shadowOffset
        let start = max(100, ceil(startButton.intrinsicContentSize.width)), cancel = max(90, ceil(cancelButton.intrinsicContentSize.width))
        y = bounds.height - pad + 4 - high
        startButton.frame = NSRect(x: bounds.width - pad - start, y: y, width: start, height: high)
        cancelButton.frame = NSRect(x: bounds.width - pad - start - 12 - cancel, y: y, width: cancel, height: high)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        ctx.fill(bounds)
    }
}

extension BrowserWindowController {
    /// (Tests) What the sheet answers; it isn't shown.
    static var testBuildAnswer: ((ArtifactBuildSheetView) -> ArtifactBuildChoice?)?

    /// `version`: an older one that is looked at (nil: the latest). `picked`: the file of the frame that is picked.
    func buildDesign(_ artifact: AereArtifact, version: AereArtifactVersion?, picked: String?) {
        let pane = agentPaneController, storage = AereArtifacts.storage
        Task { @MainActor [weak self] in
            let number = version?.version ?? AereArtifacts.artifact(artifact.id)?.latestVersion ?? artifact.latestVersion
            let frames = await Task.detached { ArtifactDesign(reading: ArtifactFiles.data(artifact.id, version: number, file: ArtifactDesign.file, storage: storage)).frames }.value
            _ = await pane.findAgents(within: ArtifactCommentSending.findTimeout)
            guard let self else { return }
            guard !frames.isEmpty else { return self.rootView.pageNotice.show("This design has no frames yet.", kind: .info) }
            let agents = AgentThreadCommand.aliases.map(\.kind).filter { kind in pane.knownChoices.contains { $0.kind == kind && $0.isAvailable } }
            let content = ArtifactBuildSheetView(frames: frames, picked: picked, projects: AereProjects.list(profileID: artifact.profileID),
                                                 project: artifact.projectID, hasChat: artifact.projectID == nil, agents: agents)
            let done: (ArtifactBuildChoice?) -> Void = { [weak self] choice in
                guard let self, let choice else { return }
                Task { @MainActor in await self.build(artifact, version: number, choice, isAll: choice.frames.count == frames.count) }
            }
            if let answer = Self.testBuildAnswer { return done(answer(content)) }
            guard !self.isTesting, let window = self.window else { return }
            ArtifactBuildSheetController(content).begin(in: window, done: done)
        }
    }

    private func build(_ artifact: AereArtifact, version: Int, _ choice: ArtifactBuildChoice, isAll: Bool) async {
        switch await choice.start(artifact, version: version, isAll: isAll, pane: agentPaneController) {
        case .success(let started): if let started { rootView.pageNotice.show("Started \(started.id) with \(started.agent).", kind: .saved) }
        case .failure(let refusal): rootView.pageNotice.show(refusal.text, kind: .problem)
        }
        refreshProjectDesk()
    }
}

extension ArtifactBuildChoice {
    /// The thread that builds it now. Nil: the design's own chat was asked to. `fromAfar`: from the person's phone.
    @MainActor
    func start(_ artifact: AereArtifact, version: Int, isAll: Bool, pane: AgentPaneController, fromAfar: Bool = false) async -> Result<ProjectMCPTools.Started?, ArtifactRefusal> {
        guard let project, let agent else {
            let task = Self.task(artifact, version: version, frames: frames, isAll: isAll)
            if let why = await ArtifactCommentSending.say(task, about: nil, of: artifact, pane: pane, fromAfar: fromAfar) { return .failure(ArtifactRefusal(why)) }
            return .success(nil)
        }
        var design = artifact, number = version
        if project != artifact.projectID {
            do {
                let (id, storage) = (artifact.id, AereArtifacts.storage)
                let payload = try await Task.detached { try ArtifactFiles.payload(of: id, version: version, entry: ArtifactDesign.file, storage: storage) }.value
                var maker = ArtifactMaker.person(for: artifact)
                maker.projectID = project
                design = try await AereArtifacts.create(title: artifact.title, kind: .design, summary: artifact.summary, payload: payload, by: maker)
                number = 1
            } catch { return .failure(error as? ArtifactRefusal ?? ArtifactRefusal(error.localizedDescription)) }
        }
        let task = Self.task(design, version: number, frames: frames, isAll: isAll)
        switch await ProjectMCPTools.startThread(agent, title: AgentAttentionCaption.singleLine("Build \(artifact.title)", limit: 80), task: task, in: project,
                                                 byCoordinator: nil, owner: pane) {
        case .success(let started): return .success(started)
        case .failure(let refusal): return .failure(ArtifactRefusal(refusal.text))
        }
    }
}
