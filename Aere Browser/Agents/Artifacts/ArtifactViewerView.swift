//
//  ArtifactViewerView.swift
//  Aere Browser
//
//  (Agent experience PR C) An artifact with its 44 pt toolbar, beside the chat (mockup 13) or filling a tab (mockup 15):
//  what it is, its version, who made it, Open in tab, Share, ··· and ×. Following the latest version it reloads in place
//  when an agent saves a new one, keeping where it was scrolled to, and says so with Undo (which shows the version before,
//  in this view only). The menus are in ArtifactMenus.swift, saving in ArtifactExport.swift.
//
//  (PR D) `commentButton` and `bottomTray` hold the Comment button and the comments' tray (`ArtifactCommentsController`).
//

import AereAgentKit
import AppKit
import QuartzCore

@MainActor
final class ArtifactViewerView: FlippedDrawnView, NSTextFieldDelegate {
    enum Place { case besideChat, tab }

    /// The widths a page can be laid out at.
    enum PageWidth: CGFloat, CaseIterable {
        case desktop = 1_280, tablet = 820, phone = 390
        var title: String {
            switch self {
            case .desktop: "Desktop"
            case .tablet: "Tablet"
            case .phone: "Phone"
            }
        }
    }

    /// Mode on the unified pan/zoom canvas: Interact (live scripts, default), Edit (scripts paused for hand editing), Comment (pins over live state).
    enum CanvasMode: String, CaseIterable {
        case interact, edit, comment
        var title: String {
            switch self {
            case .interact: "Interact"
            case .edit: "Edit"
            case .comment: "Comment"
            }
        }
    }

    static let barHeight: CGFloat = 44
    static let pageTabsHeight: CGFloat = 32

    let place: Place
    let surface = ArtifactSurfaceView()
    private(set) var artifactID: UUID?
    /// The version on screen (nil: none: deleted, not here, or still being read).
    private(set) var version: Int?
    /// New versions show as they come (false: the person picked an older one).
    var followsLatest = true
    /// Shown instead of the artifact ("This artifact was deleted").
    private(set) var message: String?
    /// Only this profile's artifacts show.
    var profileID: UUID?
    private(set) var pageWidth: PageWidth?
    /// (Designs) The frame that is played full-frame, by its file; nil: the pan/zoom canvas.
    var playing: String?
    /// Active mode on the unified pan/zoom canvas (defaults to live interactive boards).
    var canvasMode: CanvasMode = .interact
    /// Live zoom factor reported by the unified pan/zoom canvas (`1.0` = 100%) and its authoritative rounded display percent.
    var canvasZoom: Double = 1
    var canvasZoomPercent: Int = 100
    /// Optional page tabs defined in `design.json` (`"pages"` / per-frame `"page"`). Shown when count >= 2.
    var designPages: [String] = []
    var activeDesignPage: String?
    /// The content on screen: a design's version may be written again.
    private var shownHash: String?
    var isDrawingShown = false
    /// What is picked on the canvas: the frame it is on.
    var pickedFrame: (file: String, name: String)?
    var commentButtonIsOn: Bool {
        get { comments.button.isOn }
        set { comments.button.isOn = newValue }
    }
    /// Console errors of the version on screen.
    private(set) var errors: [String] = []

    var onClose: (() -> Void)?
    var onOpenInTab: ((UUID) -> Void)?
    /// Set when showing an artifact that lives on another Mac.
    var remote: RemoteArtifactStore? {
        didSet {
            guard remote !== oldValue else { return }
            remoteObserver.map(NotificationCenter.default.removeObserver)
            remoteObserver = remote.map { store in
                NotificationCenter.default.addObserver(forName: RemoteArtifactStore.changed, object: store, queue: .main) { [weak self] note in
                    let id = note.userInfo?["artifact"] as? UUID
                    MainActor.assumeIsolated {
                        guard let self, id == nil || id == self.artifactID else { return }
                        self.handleRemoteChanged()
                    }
                }
            }
        }
    }
    var remotePlace: UUID?
    var isRemote: Bool { remote != nil }
    var onRemoteOpenLink: ((URL) -> Void)?
    var onRemoteNotice: ((String, PageNoticeView.Kind) -> Void)?
    var onRemoteDeleted: (() -> Void)?
    private var remoteObserver: NSObjectProtocol?

    /// Beside the chat: its toolbar lines up with the page's header.
    var topBarHeight = ArtifactViewerView.barHeight { didSet { if topBarHeight != oldValue { relayout() } } }
    /// The window is too narrow for both: the viewer covers the chat and "← Chat" goes back to it.
    var coversChat = false { didSet { if coversChat != oldValue { relayout() } } }

    /// (PR D) Sits left of Open in tab; its width is its `intrinsicContentSize`'s.
    var commentButton: NSView? { didSet { swap(oldValue, commentButton) } }
    /// (PR D) Sits under the artifact, as tall as its `intrinsicContentSize`.
    var bottomTray: NSView? { didSet { swap(oldValue, bottomTray) } }

    let titleLabel = ArtifactTitleLabel(labelWithString: "")
    let renameField = NSTextField(string: "")
    let versionButton = ProjectHeaderTitleButton(identifier: "aere.artifact.versions", label: "Versions")
    let widthButton = ProjectHeaderTitleButton(identifier: "aere.artifact.width", label: "Page width")
    let coveragePill = ArtifactCoveragePill()
    let captionLabel = ScribbleLabels.body("", size: 12)
    private struct CoverageCacheKey: Equatable {
        let artifactID: UUID
        let version: Int
        let sha256: String
        let spec: ArtifactKindSpec
    }
    private var cachedCoverage: (key: CoverageCacheKey, value: RemoteArtifactCoverage?)?
    private var desiredCoverageKey: CoverageCacheKey?
    private var coverageTask: Task<Void, Never>?
    let backButton = ProjectHeaderTextButton(identifier: "aere.artifact.back", label: "Back to the chat")
    let openInTabButton = ScribbleIconButton(glyph: .expand, identifier: "aere.artifact.openInTab", label: "Open in tab")
    let shareButton = ScribbleIconButton(glyph: .download, identifier: "aere.artifact.share", label: "Share")
    let moreButton = ScribbleIconButton(glyph: .sliders, identifier: "aere.artifact.more", label: "More")
    let modeToggle = ArtifactCanvasModeToggle()
    let pageTabsView = ArtifactPageTabsView()
    let playButton = ScribbleIconButton(glyph: .play, identifier: "aere.artifact.play", label: "Play")
    let closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.artifact.close", label: "Close the artifact")
    let messageLabel = ScribbleLabels.title("", size: 17)
    let messageRetryButton: ScribbleNSButton
    let messageCloseButton: ScribbleNSButton
    private var messageOffersRetry = false
    /// The address under the pointer.
    private let linkLabel = ScribbleLabels.body("", size: 11)
    private(set) weak var toast: ArtifactUpdatedToast?
    /// (PR D) Comment mode, the pins over the artifact and their tray.
    private(set) var comments: ArtifactCommentsController!
    private var iconRect = NSRect.zero

    init(place: Place) {
        self.place = place
        messageRetryButton = .make("Try again", identifier: "aere.artifact.message.retry", target: nil, action: nil)
        messageCloseButton = .make("Close", identifier: "aere.artifact.message.close", target: nil, action: nil)
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.artifact.viewer", label: "Artifact")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        build()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(artifactsChanged(_:)), name: AereArtifacts.changed, object: nil)
        // A project renamed (the tab's address), a thread deleted ("by t1 (deleted)").
        center.addObserver(self, selector: #selector(projectsChanged), name: ProjectSpaces.didChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(specChanged(_:)), name: ArtifactSpecStore.changed, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit {
        remoteObserver.map(NotificationCenter.default.removeObserver)
    }

    private func build() {
        ScribbleLabels.identify(titleLabel, "aere.artifact.title", label: "Artifact")
        titleLabel.font = AereTheme.nsBodyFont(size: 14, weight: .semibold)
        titleLabel.textColor = AereTheme.Swatch.ink.nsColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.toolTip = "Double-click to rename"
        titleLabel.onDoubleClick = { [weak self] in self?.beginRename() }
        ScribbleLabels.makePlain(renameField, font: AereTheme.nsBodyFont(size: 14, weight: .semibold), multiline: false)
        ScribbleLabels.identify(renameField, "aere.artifact.rename", label: "Artifact title")
        renameField.delegate = self
        renameField.isHidden = true
        ScribbleLabels.identify(captionLabel, "aere.artifact.caption")
        ScribbleLabels.identify(messageLabel, "aere.artifact.message")
        messageLabel.alignment = .center
        ScribbleLabels.identify(linkLabel, "aere.artifact.link", label: "Link")
        linkLabel.drawsBackground = true
        linkLabel.backgroundColor = AereTheme.Swatch.card.nsColor
        linkLabel.lineBreakMode = .byTruncatingMiddle
        linkLabel.isHidden = true
        for button in [versionButton, widthButton] { button.titleFont = AereTheme.nsBodyFont(size: 12, weight: .semibold) }
        versionButton.onPress = { [weak self] in self?.popUp { $0.versionMenu() } from: { $0.versionButton } }
        widthButton.onPress = { [weak self] in self?.popUp { $0.widthMenu() } from: { $0.widthButton } }
        coveragePill.onPress = { [weak self] anchor in
            guard let coverage = self?.coveragePill.coverage else { return }
            ArtifactCoveragePopoverController.present(coverage, from: anchor)
        }
        backButton.title = "← Chat"
        backButton.onPress = { [weak self] in self?.onClose?() }
        shareButton.iconImage = Self.shareIcon
        moreButton.iconImage = Self.moreIcon
        for (button, action) in [(openInTabButton, #selector(openInTabPressed)), (shareButton, #selector(sharePressed)),
                                 (moreButton, #selector(morePressed)), (playButton, #selector(playPressed)), (closeButton, #selector(closePressed))] {
            button.target = self
            button.action = action
        }
        messageRetryButton.target = self
        messageRetryButton.action = #selector(retryRemotePressed)
        messageCloseButton.target = self
        messageCloseButton.action = #selector(closePressed)
        modeToggle.onSelect = { [weak self] mode in
            self?.setCanvasMode(mode)
        }
        modeToggle.onResetZoom = { [weak self] in
            self?.surface.canvas?.stepZoom(0)
        }
        pageTabsView.onSelect = { [weak self] page in
            self?.selectDesignPage(page)
        }
        surface.onLink = { [weak self] url in self?.openLink(url) }
        surface.onHoverLink = { [weak self] url in self?.showLink(url) }
        surface.onErrors = { [weak self] list in self?.errors = list }
        wireCanvas()
        [surface, titleLabel, renameField, versionButton, coveragePill, captionLabel, widthButton, backButton, openInTabButton, shareButton, modeToggle, pageTabsView, playButton,
         moreButton, closeButton, messageLabel, messageRetryButton, messageCloseButton, linkLabel].forEach(addSubview)
        comments = ArtifactCommentsController(viewer: self)
        refreshBar()
    }

    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    /// The toolbar's empty parts don't reach what is under the viewer.
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func keyDown(with event: NSEvent) {
        guard !isRenaming,
              version != nil,
              isCanvas, !isSlides, playing == nil,
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              let chars = event.charactersIgnoringModifiers else {
            return super.keyDown(with: event)
        }
        switch chars {
        case "1": setCanvasMode(.interact)
        case "2": setCanvasMode(.edit)
        case "3": setCanvasMode(.comment)
        default: super.keyDown(with: event)
        }
    }

    var browser: BrowserWindowController? { window?.windowController as? BrowserWindowController }

    /// The artifact on screen (nil: deleted, another profile's, or none).
    var artifact: AereArtifact? {
        if let remote { return remote.artifactModel(artifactID) }
        guard let artifact = AereArtifacts.artifact(artifactID), profileID == nil || artifact.profileID == profileID else { return nil }
        return artifact
    }

    var shownVersion: AereArtifactVersion? {
        guard let artifactID, let version else { return nil }
        if let remote { return remote.versionModel(version, of: artifactID) }
        return AereArtifacts.version(version, of: artifactID)
    }

    var allVersions: [AereArtifactVersion] {
        guard let artifactID else { return [] }
        if let remote { return remote.versionModels(of: artifactID) }
        return AereArtifacts.versions(of: artifactID)
    }

    // MARK: Showing

    /// Shows the artifact; `version` nil (or the latest) follows the latest.
    func show(_ id: UUID, version wanted: Int? = nil) {
        if id != artifactID || remote != nil {
            endRename(commit: false)
            leaveDesign()
            setPageWidth(nil)
            canvasMode = .interact
            canvasZoom = 1
            canvasZoomPercent = 100
            designPages = []
            activeDesignPage = nil
        }
        remote = nil
        remotePlace = nil
        toast?.removeFromSuperview()
        artifactID = id
        version = nil
        followsLatest = true
        if let wanted, let artifact, wanted != artifact.latestVersion, AereArtifacts.version(wanted, of: id) != nil {
            followsLatest = false
            present(wanted)
        }
        refresh()
    }

    /// Shows a remote Mac's artifact in this same viewer (pan/zoom canvas, Edit/Play, versions, comments, export).
    func showRemote(_ id: UUID, in place: UUID, store: RemoteArtifactStore, version wanted: Int? = nil) {
        if id != artifactID || remote !== store {
            endRename(commit: false)
            leaveDesign()
            setPageWidth(nil)
            canvasMode = .interact
            canvasZoom = 1
            canvasZoomPercent = 100
            designPages = []
            activeDesignPage = nil
        }
        remote = store
        remotePlace = place
        store.remember(place: place, for: id)
        toast?.removeFromSuperview()
        artifactID = id
        version = nil
        followsLatest = true
        if let wanted, let info = store.remoteInfo(id), wanted != info.version, store.versionModel(wanted, of: id) != nil {
            followsLatest = false
            present(wanted)
        }
        refresh()
        guard store.remoteInfo(id) == nil || store.isMissing(id) else { return }
        Task { @MainActor [weak self, weak store] in
            guard let self, let store else { return }
            _ = await store.fetchInfo(id, in: place, force: true)
            guard self.artifactID == id, self.remote === store else { return }
            self.refresh()
        }
    }

    /// Shows a line instead of an artifact.
    func showMessage(_ text: String) {
        artifactID = nil
        settle(message: text)
    }

    @objc func retryRemotePressed() {
        guard let remote, let remotePlace, let artifactID else { return }
        settle(message: "Loading from \(remote.machineName)\u{2026}", offersRetry: false)
        Task { @MainActor [weak self, weak remote] in
            guard let self, let remote else { return }
            _ = await remote.retry(artifactID, in: remotePlace)
            guard self.artifactID == artifactID, self.remote === remote else { return }
            self.refresh()
        }
    }

    /// A version the person picked in the menu (the latest: following it again).
    func pick(_ number: Int) {
        guard let artifact, allVersions.contains(where: { $0.version == number }) else { return }
        toast?.removeFromSuperview()
        followsLatest = number == artifact.latestVersion
        if number != version {
            withdrawPart()
            present(number)
        }
        refreshBar()
    }

    /// Loads the version on screen again.
    func reload() {
        guard let version else { return refresh() }
        present(version, keepingScroll: true)
    }

    /// Lets go of the sandboxed view (the viewer closed, or its tab sleeps).
    func close() {
        NotificationCenter.default.removeObserver(self)
        remoteObserver = nil
        comments.close()
        coverageTask?.cancel()
        coverageTask = nil
        leaveDesign()
        surface.close()
        version = nil
    }

    /// The design on screen goes: what the person changes next in it is a new version.
    private func leaveDesign() {
        guard let artifactID, isTypedIn || playing != nil else { return }
        withdrawPart()
        playing = nil
        guard !isRemote else { return }
        // (What was changed last still belongs to it.)
        guard let canvas = surface.canvas else { return ArtifactDesignEdits.endSitting(artifactID) }
        canvas.saved { ArtifactDesignEdits.endSitting(artifactID) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // (A tab that isn't the one on screen offers nothing; picked again there, it does.)
        surface.canvas?.call("aereCanvas.dropPick()")
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { withdrawPart() }
        super.viewWillMove(toWindow: newWindow)
    }

    func present(_ number: Int, keepingScroll: Bool = false) {
        guard let artifactID else { return }
        version = number
        shownHash = shownVersion?.sha256
        errors = []
        showLink(nil)
        if let remote, let remotePlace, let artifact, let row = remote.versionModel(number, of: artifactID) {
            surface.showRemote(artifactID, title: artifact.title, kind: artifact.kind, row: row, store: remote, place: remotePlace, keepingScroll: keepingScroll, playing: playing)
            return
        }
        surface.show(artifactID, version: number, keepingScroll: keepingScroll, playing: playing)
    }

    private func settle(message text: String?, offersRetry: Bool = false) {
        if version != nil {
            leaveDesign()
            surface.close()
        }
        version = nil
        message = text
        messageOffersRetry = offersRetry
        errors = []
        toast?.removeFromSuperview()
        endRename(commit: false)
        refreshBar()
    }

    @objc private func artifactsChanged(_ note: Notification) {
        guard !isRemote else { return }
        if let id = note.object as? UUID, id != artifactID { return }
        if let canvas = surface.canvas, note.userInfo?[AereArtifacts.originKey] as? ArtifactCanvas === canvas, followsLatest, let artifact,
           let row = AereArtifacts.version(artifact.latestVersion, of: artifact.id) {
            // What this very canvas shows was saved.
            canvas.adopt(row)
            surface.adopt(row)
            (version, shownHash) = (row.version, row.sha256)
        }
        refresh()
    }

    private func handleRemoteChanged() {
        guard let remote, let artifactID else { return }
        if let info = remote.remoteInfo(artifactID), remote.isOwnChange(info.change), followsLatest,
           let canvas = surface.canvas, let row = remote.versionModel(info.version ?? 1, of: artifactID) {
            canvas.adopt(row)
            surface.adopt(row)
            (version, shownHash) = (row.version, row.sha256)
        }
        refresh()
        refreshModePalette()
        tellComments()
    }

    @objc private func projectsChanged() {
        guard artifactID != nil else { return }
        refreshBar()
        refreshCanvas()
    }

    @objc private func specChanged(_ note: Notification) {
        guard !isRemote, let artifact else { return }
        if let project = note.object as? UUID, project != artifact.projectID { return }
        cachedCoverage = nil
        refreshCoverage(for: artifact)
    }

    private func refreshCoverage(for artifact: AereArtifact?) {
        guard let artifact, let shown = shownVersion else {
            desiredCoverageKey = nil
            coverageTask?.cancel()
            coverageTask = nil
            coveragePill.show(nil)
            return
        }
        if let remote {
            desiredCoverageKey = nil
            coverageTask?.cancel()
            coverageTask = nil
            coveragePill.show(remote.coverage(for: artifact.id, version: shown.version, stamp: shown.sha256))
            return
        }
        guard let projectID = artifact.projectID, let spec = ArtifactSpecStore.spec(for: projectID, kind: artifact.kind), spec.hasChecklist else {
            desiredCoverageKey = nil
            coverageTask?.cancel()
            coverageTask = nil
            cachedCoverage = nil
            coveragePill.show(nil)
            return
        }
        let key = CoverageCacheKey(artifactID: artifact.id, version: shown.version, sha256: shown.sha256, spec: spec)
        desiredCoverageKey = key
        if let cachedCoverage, cachedCoverage.key == key {
            coverageTask?.cancel()
            coverageTask = nil
            coveragePill.show(cachedCoverage.value)
            return
        }
        coverageTask?.cancel()
        coverageTask = nil
        coveragePill.show(nil)
        relayout()
        let (id, number, entry, kind, storage, stamp) = (artifact.id, shown.version, shown.entry, artifact.kind, AereArtifacts.storage, shown.sha256)
        coverageTask = Task { @MainActor [weak self] in
            let evaluated = await Task.detached(priority: .utility) { () -> RemoteArtifactCoverage? in
                guard let payload = try? ArtifactFiles.payload(of: id, version: number, entry: entry, storage: storage) else { return nil }
                return ArtifactSpecEvaluator.evaluate(spec, kind: kind, payload: payload).remote(version: number, stamp: stamp)
            }.value
            guard !Task.isCancelled, let self, self.desiredCoverageKey == key,
                  self.artifactID == id, self.version == number else { return }
            self.coverageTask = nil
            self.cachedCoverage = (key, evaluated)
            self.coveragePill.show(evaluated)
            self.relayout()
        }
    }

    private func refresh() {
        guard let artifactID else { return }
        if let remote {
            if remote.isGone(artifactID) { return settle(message: "This artifact was deleted on \(remote.machineName)", offersRetry: false) }
            if remote.isMissing(artifactID) {
                return settle(message: remote.lastProblem[artifactID] ?? "This artifact isn\u{2019}t available on \(remote.machineName).", offersRetry: true)
            }
            if !remote.isConnected, remote.remoteInfo(artifactID) == nil {
                return settle(message: remote.lastProblem[artifactID] ?? "\(remote.machineName) isn\u{2019}t connected.", offersRetry: true)
            }
            guard let artifact = remote.artifactModel(artifactID) else {
                if let problem = remote.lastProblem[artifactID] { return settle(message: problem, offersRetry: true) }
                return settle(message: "Loading from \(remote.machineName)\u{2026}", offersRetry: false)
            }
            guard remote.remoteInfo(artifactID) != nil else {
                if let problem = remote.lastProblem[artifactID] { return settle(message: problem, offersRetry: true) }
                return settle(message: "Loading from \(remote.machineName)\u{2026}", offersRetry: false)
            }
            message = nil
            messageOffersRetry = false
            if let version, !followsLatest, remote.versionModel(version, of: artifactID) == nil { followsLatest = true }
            if version == nil {
                followsLatest = true
                present(artifact.latestVersion)
            } else if followsLatest, version != artifact.latestVersion {
                if let canvas = surface.canvas, canvas.isReady {
                    canvas.whenFree { [weak self, weak canvas] in if let self, surface.canvas === canvas { goOn() } }
                } else { goOn() }
            } else if followsLatest, isTypedIn, let row = shownVersion, row.sha256 != shownHash {
                if let canvas = surface.canvas, canvas.isReady, canvas.served == row.version {
                    shownHash = row.sha256
                    surface.adopt(row)
                    canvas.show(row)
                } else {
                    present(row.version, keepingScroll: true)
                }
            }
            refreshBar()
            refreshCanvas()
            return
        }
        guard AereArtifacts.artifact(artifactID) != nil else {
            // Still being read at launch: nothing yet, `changed` follows.
            return settle(message: AereArtifacts.isLoaded ? "This artifact was deleted" : nil)
        }
        guard let artifact else { return settle(message: "This artifact is in another profile") }
        // At launch the artifacts are read before their versions: wait for both (the surface shows nothing without them).
        if !AereArtifacts.isLoaded, AereArtifacts.version(artifact.latestVersion, of: artifactID) == nil { return settle(message: nil) }
        message = nil
        if let version, !followsLatest, AereArtifacts.version(version, of: artifactID) == nil {
            followsLatest = true  // that version isn't kept any more
        }
        if version == nil {
            followsLatest = true  // (also back after an undone delete)
            present(artifact.latestVersion)
        } else if followsLatest, version != artifact.latestVersion {
            // (Never from under the person's hands.)
            if let canvas = surface.canvas, canvas.isReady {
                canvas.whenFree { [weak self, weak canvas] in if let self, surface.canvas === canvas { goOn() } }
            } else { goOn() }
        } else if followsLatest, isTypedIn, let row = shownVersion, row.sha256 != shownHash {
            // The same version, written again: an agent that draws one frame after the other, or the person in another view.
            if let canvas = surface.canvas, canvas.isReady, canvas.served == row.version {
                shownHash = row.sha256
                surface.adopt(row)
                canvas.show(row)
            } else if let canvas = surface.canvas, canvas.isReady {
                canvas.whenFree { [weak self, weak canvas] in
                    guard let self, surface.canvas === canvas, let row = shownVersion, row.sha256 != shownHash else { return }
                    present(row.version, keepingScroll: true)
                }
            } else {
                present(row.version, keepingScroll: true)
            }
        }
        refreshBar()
        refreshCanvas()
    }

    /// To the newest version.
    private func goOn() {
        guard followsLatest, let artifact, let before = version, before != artifact.latestVersion else { return }
        present(artifact.latestVersion, keepingScroll: true)
        if !isTypedIn || shownVersion?.madeByAgent.isEmpty == false { announceUpdate(artifact, from: before) }
        refreshBar()
    }

    // MARK: "Updated to v4 · Undo"

    static func updatedMessage(_ version: AereArtifactVersion) -> String {
        "Updated to v\(version.version) by \(version.madeBy)" + (version.note.isEmpty ? "" : " · “\(version.note)”")
    }

    private func announceUpdate(_ artifact: AereArtifact, from before: Int) {
        toast?.removeFromSuperview()
        guard let latest = (remote?.versionModel(artifact.latestVersion, of: artifact.id) ?? AereArtifacts.version(artifact.latestVersion, of: artifact.id)) else { return }
        let toast = ArtifactUpdatedToast()
        toast.onUndo = { [weak self, weak toast] in
            toast?.removeFromSuperview()
            self?.pick(before)
        }
        layoutSubtreeIfNeeded()
        toast.present(Self.updatedMessage(latest), seconds: 8, in: self, anchor: toastPlace)
        self.toast = toast
    }

    // MARK: Renaming

    var isRenaming: Bool { !renameField.isHidden }

    func beginRename() {
        guard let artifact, !isRenaming else { return }
        renameField.stringValue = artifact.title
        renameField.isHidden = false
        relayout()
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(renameField)
        renameField.currentEditor()?.selectAll(nil)
    }

    func endRename(commit: Bool) {
        guard isRenaming else { return }
        let text = renameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        renameField.isHidden = true
        if let editor = renameField.currentEditor(), window?.firstResponder === editor { window?.makeFirstResponder(self) }
        relayout()
        if commit, !text.isEmpty, let artifact, text != artifact.title {
            if let remote, let remotePlace {
                Task { @MainActor [weak self] in
                    if let problem = await remote.rename(artifact.id, to: text, in: remotePlace) {
                        self?.onRemoteNotice?(problem, .problem)
                    }
                    self?.refreshBar()
                }
            } else {
                AereArtifacts.rename(artifact.id, to: text)
            }
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)): endRename(commit: false)
        case #selector(NSResponder.insertNewline(_:)): endRename(commit: true)
        default: return false
        }
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) { endRename(commit: true) }

    // MARK: Width

    /// Offered while playing a frame live (Edit mode uses the canvas's own zoom/fit).
    var offersWidths: Bool { playing != nil && version != nil }

    func setPageWidth(_ width: PageWidth?) {
        pageWidth = width
        surface.layoutWidth = width?.rawValue
        surface.needsLayout = true
        refreshBar()
    }

    // MARK: Links

    private func openLink(_ url: URL) {
        // Web pages, and mailto: in the mail app, as from any page; never another scheme, a file, or Aere's own.
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "mailto" {
            _ = AereAppController.shared.engine.openExternally(url)
            return
        }
        guard ["http", "https"].contains(scheme) else { return }
        if isRemote {
            onRemoteOpenLink?(url)
            return
        }
        guard let browser else { return }
        browser.openTab(url: url)
        browser.focusSelectedContent()
    }

    private func showLink(_ url: URL?) {
        linkLabel.stringValue = url.map { " \($0.absoluteString) " } ?? ""
        linkLabel.isHidden = url == nil
        if url != nil { relayout() }
    }

    // MARK: Buttons

    private func popUp(_ menu: (ArtifactViewerView) -> NSMenu?, from view: (ArtifactViewerView) -> NSView) {
        guard let menu = menu(self) else { return }
        if let browser {
            browser.popUpProjectMenu(menu, from: view(self))
        } else {
            let anchor = view(self)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.maxY + 4), in: anchor)
        }
    }

    @objc private func openInTabPressed() { if let artifactID { onOpenInTab?(artifactID) } }
    @objc private func sharePressed() {
        guard let id = artifactID, let shown = shownVersion else { return }
        if let remote {
            let count = remote.remoteInfo(id)?.isAlone == true ? 1 : 2
            popUp({ $0.shareMenu(fileCount: count) }, from: { $0.shareButton })
            return
        }
        let storage = AereArtifacts.storage
        Task { @MainActor [weak self] in
            let files = await Task.detached(priority: .userInitiated) { ArtifactFiles.list(id, version: shown.version, storage: storage).count }.value
            guard let self, self.window != nil, self.artifactID == id, self.shownVersion?.version == shown.version else { return }
            self.popUp { $0.shareMenu(fileCount: files) } from: { $0.shareButton }
        }
    }
    @objc private func morePressed() { popUp { $0.moreMenu() } from: { $0.moreButton } }
    @objc private func closePressed() { onClose?() }

    // MARK: The bar

    /// Number of open comments shown on the floating Option C Comment button badge.
    var openCommentCount: Int {
        guard let artifactID, version != nil else { return 0 }
        if let remote { return remote.designComments(of: artifactID).count }
        return ArtifactComments.open(artifactID).count
    }

    func refreshModePalette() {
        let before = modeToggle.preferredSize.width
        modeToggle.mode = canvasMode
        modeToggle.commentCount = openCommentCount
        modeToggle.zoomPercent = canvasZoomPercent
        if modeToggle.preferredSize.width != before { relayout() }
    }

    func refreshBar() {
        let artifact = version == nil ? nil : self.artifact
        if let artifact {
            titleLabel.attributedStringValue = title(artifact)
            titleLabel.setAccessibilityValue(artifact.title)
            setAccessibilityLabel(ArtifactLook.spoken(artifact))
            versionButton.title = "v\(version ?? artifact.latestVersion)"
            versionButton.setAccessibilityValue(versionButton.title)
            captionLabel.stringValue = caption(artifact)
            widthButton.title = pageWidth?.title ?? "Fit"
            widthButton.setAccessibilityValue(widthButton.title)
            refreshModePalette()
            pageTabsView.show(pages: designPages, active: activeDesignPage)
            playButton.glyph = playing == nil ? .play : .easel
            playButton.setAccessibilityLabel(isSlides ? "Present" : playing == nil ? "Play" : "Back to the design")
            refreshCoverage(for: artifact)
        } else {
            coveragePill.show(nil)
            setAccessibilityLabel(message ?? "Artifact")
        }
        messageLabel.stringValue = message ?? ""
        comments?.refresh()
        relayout()
    }

    private func title(_ artifact: AereArtifact) -> NSAttributedString {
        let bold: [NSAttributedString.Key: Any] = [.font: AereTheme.nsBodyFont(size: 14, weight: .semibold), .foregroundColor: AereTheme.Swatch.ink.nsColor]
        guard place == .tab else { return NSAttributedString(string: artifact.title, attributes: bold) }
        let text = NSMutableAttributedString(string: "aere://artifact/", attributes: [
            .font: AereTheme.nsBodyFont(size: 14), .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor])
        text.append(NSAttributedString(string: ArtifactAddress.shortPath(artifact), attributes: bold))
        return text
    }

    /// "by t1 · 12m" (the version on screen); in a tab, what the page may do.
    private func caption(_ artifact: AereArtifact) -> String {
        guard place == .besideChat else { return isRemote ? "On \(remote?.machineName ?? "other Mac") · sandboxed" : "Artifact · sandboxed, no network" }
        guard let shown = shownVersion else { return "" }
        let by = shown.madeBy == artifact.madeBy ? (isRemote ? "by \(artifact.madeBy)" : ArtifactLook.maker(artifact)) : "by \(shown.madeBy)"
        let whereText = isRemote ? " · \(remote?.machineName ?? "other Mac")" : ""
        let lineageText = isRemote ? "" : (AereArtifacts.lineage(of: artifact).map { " · \($0)" } ?? "")
        return "\(by) · \(AgentsSideRowView.ago(shown.createdAt))\(whereText)\(lineageText)"
    }

    private func swap(_ old: NSView?, _ new: NSView?) {
        guard old !== new else { return }
        old?.removeFromSuperview()
        if let new { addSubview(new) }
        relayout()
    }

    private func relayout() {
        needsLayout = true
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        // Wide enough for a desktop page: no width to choose any more.
        if pageWidth != nil, playing == nil, newSize.width >= PageWidth.desktop.rawValue { setPageWidth(nil) }
        relayout()
    }

    override func layout() {
        super.layout()
        let showsArtifact = version != nil
        let bar = topBarHeight
        func center(_ view: NSView, x: CGFloat, width: CGFloat, height: CGFloat) {
            view.frame = NSRect(x: x, y: ((bar - height) / 2).rounded(), width: max(0, width), height: height)
        }
        // Right to left: ×, ···, Share, Open in tab, Play, Comment.
        var right = bounds.width - 10
        func place(_ view: NSView, shown: Bool, width: CGFloat = 28, height: CGFloat = 28) {
            view.isHidden = !shown
            guard shown else { return }
            right -= width
            center(view, x: right, width: width, height: height)
            right -= 8
        }
        let beside = self.place == .besideChat
        place(closeButton, shown: beside && !coversChat)
        place(moreButton, shown: showsArtifact)
        place(shareButton, shown: showsArtifact)
        place(openInTabButton, shown: showsArtifact && beside && onOpenInTab != nil)
        let showsModeToggle = showsArtifact && isCanvas && !isSlides && playing == nil
        place(playButton, shown: showsArtifact && isSlides)
        if playing != nil || showsModeToggle { commentButton?.isHidden = true } else if let commentButton {
            comments.button.isCompact = !beside || bounds.width < 560
            let size = commentButton.intrinsicContentSize
            place(commentButton, shown: showsArtifact, width: max(28, size.width), height: max(28, size.height))
        }
        place(widthButton, shown: showsArtifact && offersWidths, width: widthButton.preferredWidth, height: 26)

        var left: CGFloat = 16
        backButton.isHidden = !(beside && coversChat)
        if !backButton.isHidden {
            center(backButton, x: 12, width: 84, height: 26)
            left = 104
        }
        iconRect = showsArtifact ? NSRect(x: left - 2, y: (bar - 24) / 2, width: 24, height: 24) : .zero
        left += 28
        let versionWidth = versionButton.preferredWidth
        let titleRoom = max(40, right - left - versionWidth - 8)
        let titleWidth = min(titleRoom, ceil(titleLabel.attributedStringValue.size().width) + 6)
        let titleHeight = ceil(titleLabel.fittingSize.height)
        titleLabel.isHidden = !showsArtifact || isRenaming
        versionButton.isHidden = !showsArtifact || isRenaming
        center(titleLabel, x: left, width: titleWidth, height: titleHeight)
        center(versionButton, x: left + titleWidth + 6, width: versionWidth, height: 26)
        if isRenaming { center(renameField, x: left, width: right - left, height: ceil(renameField.fittingSize.height)) }
        var afterVersion = versionButton.frame.maxX + 8
        let hasMissingCoverage = coveragePill.coverage.map { !$0.isComplete } ?? false
        let showsCoverage = showsArtifact && !isRenaming && hasMissingCoverage
        if showsCoverage {
            let pillWidth = coveragePill.preferredWidth
            if afterVersion + pillWidth <= right {
                coveragePill.isHidden = false
                center(coveragePill, x: afterVersion, width: pillWidth, height: 22)
                afterVersion += pillWidth + 8
            } else {
                coveragePill.isHidden = true
            }
        } else {
            coveragePill.isHidden = true
        }
        let captionWidth = ceil(captionLabel.fittingSize.width)
        captionLabel.isHidden = !showsArtifact || isRenaming || afterVersion + captionWidth > right
        center(captionLabel, x: afterVersion, width: captionWidth, height: ceil(captionLabel.fittingSize.height))

        var contentTop = bar
        let showsPages = showsArtifact && isCanvas && !isSlides && playing == nil && designPages.count >= 2
        pageTabsView.isHidden = !showsPages
        if showsPages {
            pageTabsView.frame = NSRect(x: beside ? 1 : 0, y: contentTop, width: max(0, bounds.width - (beside ? 1 : 0)), height: Self.pageTabsHeight)
            contentTop += Self.pageTabsHeight
        }
        var tray: CGFloat = 0
        if let bottomTray, showsArtifact {
            tray = min(max(0, bottomTray.intrinsicContentSize.height), bounds.height * 0.4)
            bottomTray.frame = NSRect(x: 0, y: bounds.height - tray, width: bounds.width, height: tray)
        }
        bottomTray?.isHidden = !showsArtifact
        surface.isHidden = !showsArtifact
        surface.frame = NSRect(x: beside ? 1 : 0, y: contentTop, width: max(0, bounds.width - (beside ? 1 : 0)), height: max(0, bounds.height - contentTop - tray))
        comments.overlay.frame = surface.frame
        comments.overlay.isHidden = !showsArtifact
        modeToggle.isHidden = !showsModeToggle
        if showsModeToggle {
            let maxWidth = max(0, surface.frame.width - 16)
            modeToggle.isCompact = maxWidth < modeToggle.fullPreferredWidth
            let size = modeToggle.preferredSize
            let capsuleWidth = size.width - ArtifactCanvasModeToggle.shadowOffset
            let capsuleHeight = size.height - ArtifactCanvasModeToggle.shadowOffset
            let minX = surface.frame.minX + 8
            let maxX = max(minX, surface.frame.maxX - size.width - 8)
            let centeredX = (surface.frame.midX - capsuleWidth / 2).rounded()
            let paletteX = min(maxX, max(minX, centeredX))
            let paletteY = (surface.frame.maxY - 16 - capsuleHeight).rounded()
            modeToggle.frame = NSRect(x: paletteX, y: max(surface.frame.minY + 8, paletteY), width: size.width, height: size.height)
        }
        let hasMessage = message != nil
        messageLabel.isHidden = !hasMessage
        messageRetryButton.isHidden = !(hasMessage && messageOffersRetry)
        messageCloseButton.isHidden = !hasMessage
        let middle = bar + (bounds.height - bar) / 2
        messageLabel.frame = NSRect(x: 20, y: middle - 44, width: max(0, bounds.width - 40), height: 26)
        if hasMessage && messageOffersRetry {
            let retryWidth: CGFloat = 96, closeWidth: CGFloat = 80, gap: CGFloat = 10
            let total = retryWidth + gap + closeWidth
            let startX = (bounds.midX - total / 2).rounded()
            messageRetryButton.frame = NSRect(x: startX, y: middle, width: retryWidth, height: 28 + AereTheme.shadowOffset)
            messageCloseButton.frame = NSRect(x: startX + retryWidth + gap, y: middle, width: closeWidth, height: 28 + AereTheme.shadowOffset)
        } else {
            messageCloseButton.frame = NSRect(x: (bounds.midX - 40).rounded(), y: middle, width: 80, height: 28 + AereTheme.shadowOffset)
        }
        if !linkLabel.isHidden {
            let size = linkLabel.fittingSize
            linkLabel.frame = NSRect(x: surface.frame.minX, y: surface.frame.maxY - size.height, width: min(size.width, bounds.width * 0.8), height: size.height)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
        ctx.fill(bounds)
        // Beside the chat: the same paper as the page's header, one band.
        if place == .tab {
            ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
            ctx.fill(CGRect(x: 0, y: 0, width: bounds.width, height: topBarHeight))
        }
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: 0, y: topBarHeight - 0.5))
        ctx.addLine(to: CGPoint(x: bounds.width, y: topBarHeight - 0.5))
        if place == .besideChat, !coversChat {
            ctx.move(to: CGPoint(x: 0.5, y: 0))
            ctx.addLine(to: CGPoint(x: 0.5, y: bounds.height))
        }
        ctx.strokePath()
        guard let artifact, !iconRect.isEmpty else { return }
        if place == .tab, let icon = AereProjects.project(artifact.projectID)?.icon {
            ProjectStampPainter.draw(icon, in: iconRect, ctx: ctx, dark: dark)
        } else {
            ctx.addPath(ArtifactLook.glyph(artifact.kind).path(in: iconRect, seed: 5))
            ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.setLineWidth(1.5)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
        }
    }

    // MARK: Icons

    /// A tray with an arrow out of it, and three dots, in the pen of the other glyphs.
    private static let shareIcon = inkIcon { ctx in
        let path = CGMutablePath()
        ScribblePen.stroke(path, CGPoint(x: 9, y: 12), CGPoint(x: 9, y: 2.5), seed: 3)
        ScribblePen.stroke(path, CGPoint(x: 5.5, y: 6), CGPoint(x: 9, y: 2.5), seed: 4)
        ScribblePen.stroke(path, CGPoint(x: 12.5, y: 6), CGPoint(x: 9, y: 2.5), seed: 5)
        ScribblePen.stroke(path, CGPoint(x: 3, y: 10), CGPoint(x: 3, y: 15.5), seed: 6)
        ScribblePen.stroke(path, CGPoint(x: 3, y: 15.5), CGPoint(x: 15, y: 15.5), seed: 7)
        ScribblePen.stroke(path, CGPoint(x: 15, y: 15.5), CGPoint(x: 15, y: 10), seed: 8)
        ctx.addPath(path)
        ctx.strokePath()
    }

    private static let moreIcon = inkIcon { ctx in
        for x in [3.5, 9, 14.5] { ctx.fillEllipse(in: CGRect(x: x - 1.6, y: 7.4, width: 3.2, height: 3.2)) }
    }

    private static func inkIcon(_ draw: @escaping (CGContext) -> Void) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let ink = AereTheme.Swatch.ink.cgColor(dark: AereTheme.Swatch.isDark(NSAppearance.currentDrawing()))
            ctx.setStrokeColor(ink)
            ctx.setFillColor(ink)
            ctx.setLineWidth(1.6)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            draw(ctx)
            return true
        }
        image.cacheMode = .never  // light and dark
        return image
    }
}

/// The title: a double-click renames.
final class ArtifactTitleLabel: NSTextField {
    var onDoubleClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onDoubleClick?() }
    }
}

/// Compact floating Scribble bottom tool palette (`a21` Option C): bespoke hand-inked mode icons, sliding ink capsule, comment-count badge, active mode label, and clickable zoom readout.
final class ArtifactCanvasModeToggle: FlippedDrawnView {
    static let capsuleHeight: CGFloat = 38
    static let shadowOffset: CGFloat = 3
    static let iconButtonSize = NSSize(width: 34, height: 30)
    private static let horizontalPadding: CGFloat = 4
    private static let iconGap: CGFloat = 2
    private static let separatorLead: CGFloat = 5
    private static let separatorWidth: CGFloat = 1.5
    private static let separatorTrail: CGFloat = 6
    private static let readoutGap: CGFloat = 6
    private static let trailingPadding: CGFloat = 10

    var mode: ArtifactViewerView.CanvasMode = .interact {
        didSet {
            guard mode != oldValue else { return }
            modeLabel.stringValue = mode.title
            refreshAccessibility()
            needsLayout = true
            animateSlider = true
            needsDisplay = true
        }
    }
    var commentCount: Int = 0 {
        didSet {
            let clamped = max(0, commentCount)
            if clamped != commentCount { commentCount = clamped; return }
            guard commentCount != oldValue else { return }
            badgeView.count = commentCount
            refreshAccessibility()
            needsLayout = true
            needsDisplay = true
        }
    }
    var zoomPercent: Int = 100 {
        didSet {
            let clamped = min(400, max(3, zoomPercent))
            if clamped != zoomPercent { zoomPercent = clamped; return }
            guard zoomPercent != oldValue else { return }
            zoomButton.title = "\(zoomPercent)%"
            zoomButton.setAccessibilityLabel("Zoom \(zoomPercent)%")
            needsLayout = true
            needsDisplay = true
        }
    }
    var isPlaying: Bool {
        get { mode == .interact }
        set { mode = newValue ? .interact : .edit }
    }
    /// Collapses the active mode text label when the viewer pane is too narrow for the full capsule.
    var isCompact: Bool = false {
        didSet {
            guard isCompact != oldValue else { return }
            modeLabel.isHidden = isCompact
            needsLayout = true
            needsDisplay = true
        }
    }
    var onSelect: ((ArtifactViewerView.CanvasMode) -> Void)?
    var onResetZoom: (() -> Void)?

    /// Exposed for unit tests.
    var badgeText: String? { badgeView.text }
    var activeLabelText: String { modeLabel.stringValue }
    let zoomButton = NSButton(title: "100%", target: nil, action: nil)

    var fullPreferredWidth: CGFloat {
        let labelWidth = ceil(modeLabel.attributedStringValue.size().width)
        let zoomWidth = ceil(zoomButton.attributedTitle.size().width) + 2
        let iconsWidth = CGFloat(buttons.count) * Self.iconButtonSize.width + CGFloat(max(0, buttons.count - 1)) * Self.iconGap
        let width = Self.horizontalPadding + iconsWidth + Self.separatorLead + Self.separatorWidth + Self.separatorTrail
            + labelWidth + Self.readoutGap + zoomWidth + Self.trailingPadding
        return ceil(width) + Self.shadowOffset
    }

    var preferredSize: NSSize {
        let zoomWidth = ceil(zoomButton.attributedTitle.size().width) + 2
        let iconsWidth = CGFloat(buttons.count) * Self.iconButtonSize.width + CGFloat(max(0, buttons.count - 1)) * Self.iconGap
        let labelPart = isCompact ? 0 : ceil(modeLabel.attributedStringValue.size().width) + Self.readoutGap
        let width = Self.horizontalPadding + iconsWidth + Self.separatorLead + Self.separatorWidth + Self.separatorTrail
            + labelPart + zoomWidth + Self.trailingPadding
        return NSSize(width: ceil(width) + Self.shadowOffset, height: Self.capsuleHeight + Self.shadowOffset)
    }

    private let sliderView = SliderCapsuleView()
    private let buttons: [(mode: ArtifactViewerView.CanvasMode, button: NSButton)]
    private let badgeView = CommentBadgeView()
    private let modeLabel = NSTextField(labelWithString: ArtifactViewerView.CanvasMode.interact.title)
    private var hasPlacedSlider = false
    private var animateSlider = false
    private var separatorX: CGFloat = 0

    private final class SliderCapsuleView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    private final class CommentBadgeView: FlippedDrawnView {
        var count: Int = 0 {
            didSet {
                isHidden = count <= 0
                needsDisplay = true
            }
        }
        var text: String? { count > 0 ? (count > 99 ? "99+" : "\(count)") : nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        var preferredSize: NSSize {
            guard let text else { return .zero }
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .heavy)]
            let textWidth = ceil((text as NSString).size(withAttributes: attrs).width)
            return NSSize(width: max(15, textWidth + 7), height: 15)
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let text, let ctx = NSGraphicsContext.current?.cgContext else { return }
            let dark = AereTheme.Swatch.isDark(effectiveAppearance)
            let pill = CGPath(roundedRect: bounds.insetBy(dx: 0.9, dy: 0.9), cornerWidth: bounds.height / 2, cornerHeight: bounds.height / 2, transform: nil)
            ctx.addPath(pill)
            ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark))
            ctx.fillPath()
            ctx.addPath(pill)
            ctx.setStrokeColor(AereTheme.Swatch.card.cgColor(dark: dark))
            ctx.setLineWidth(1.8)
            ctx.strokePath()

            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .heavy),
                .foregroundColor: AereTheme.Swatch.card.resolved(dark: dark),
            ]
            let size = (text as NSString).size(withAttributes: attrs)
            (text as NSString).draw(at: NSPoint(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded()), withAttributes: attrs)
        }
    }

    override init(frame frameRect: NSRect) {
        buttons = ArtifactViewerView.CanvasMode.allCases.map { mode in
            (mode, NSButton(title: "", target: nil, action: nil))
        }
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.artifact.mode", label: "Canvas mode")
        setAccessibilityRole(.tabGroup)

        sliderView.wantsLayer = true
        sliderView.layer?.cornerRadius = Self.iconButtonSize.height / 2
        sliderView.setAccessibilityElement(false)
        addSubview(sliderView)

        for (index, entry) in buttons.enumerated() {
            let button = entry.button
            button.isBordered = false
            button.setButtonType(.momentaryChange)
            button.image = Self.iconImage(for: entry.mode)
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone
            button.toolTip = Self.tooltip(for: entry.mode)
            button.tag = index
            button.target = self
            button.action = #selector(segmentPressed(_:))
            ScribbleLabels.identify(button, "aere.artifact.mode.\(entry.mode.rawValue)", label: entry.mode.title)
            addSubview(button)
        }

        badgeView.isHidden = true
        badgeView.setAccessibilityElement(false)
        addSubview(badgeView)

        modeLabel.font = AereTheme.nsBodyFont(size: 12, weight: .bold)
        modeLabel.textColor = AereTheme.Swatch.ink.nsColor
        modeLabel.lineBreakMode = .byClipping
        modeLabel.maximumNumberOfLines = 1
        ScribbleLabels.identify(modeLabel, "aere.artifact.mode.label", label: "Active mode")
        modeLabel.setAccessibilityElement(false)
        addSubview(modeLabel)

        zoomButton.isBordered = false
        zoomButton.setButtonType(.momentaryChange)
        zoomButton.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .bold)
        zoomButton.toolTip = "Show everything (\u{2318}0)"
        zoomButton.target = self
        zoomButton.action = #selector(zoomResetPressed)
        ScribbleLabels.identify(zoomButton, "aere.artifact.zoom", label: "Zoom 100%")
        zoomButton.setAccessibilityHelp("Show everything")
        addSubview(zoomButton)

        frame.size = preferredSize
        refreshAccessibility()
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func button(for mode: ArtifactViewerView.CanvasMode) -> NSButton? {
        buttons.first(where: { $0.mode == mode })?.button
    }

    static func tooltip(for mode: ArtifactViewerView.CanvasMode) -> String {
        switch mode {
        case .interact: "Interact (1)"
        case .edit: "Edit (2)"
        case .comment: "Comment (3)"
        }
    }

    static func iconPath(for mode: ArtifactViewerView.CanvasMode) -> String {
        switch mode {
        case .interact: "M6.5 4.2L17.5 11.4 11.8 12.6 9.3 18.2Z"
        case .edit: "M5 19L6.2 14.8 15.8 5.2 18.8 8.2 9.2 17.8ZM13.8 7.2L16.8 10.2"
        case .comment: "M5 5.5H19V15.5H11.5L7.2 19.5V15.5H5Z"
        }
    }

    private static func iconImage(for mode: ArtifactViewerView.CanvasMode) -> NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let scale: CGFloat = 16.0 / 24.0
            let path = CGMutablePath()
            switch mode {
            case .interact:
                path.move(to: CGPoint(x: 6.5 * scale, y: 4.2 * scale))
                path.addLine(to: CGPoint(x: 17.5 * scale, y: 11.4 * scale))
                path.addLine(to: CGPoint(x: 11.8 * scale, y: 12.6 * scale))
                path.addLine(to: CGPoint(x: 9.3 * scale, y: 18.2 * scale))
                path.closeSubpath()
            case .edit:
                path.move(to: CGPoint(x: 5 * scale, y: 19 * scale))
                path.addLine(to: CGPoint(x: 6.2 * scale, y: 14.8 * scale))
                path.addLine(to: CGPoint(x: 15.8 * scale, y: 5.2 * scale))
                path.addLine(to: CGPoint(x: 18.8 * scale, y: 8.2 * scale))
                path.addLine(to: CGPoint(x: 9.2 * scale, y: 17.8 * scale))
                path.closeSubpath()
                path.move(to: CGPoint(x: 13.8 * scale, y: 7.2 * scale))
                path.addLine(to: CGPoint(x: 16.8 * scale, y: 10.2 * scale))
            case .comment:
                path.move(to: CGPoint(x: 5 * scale, y: 5.5 * scale))
                path.addLine(to: CGPoint(x: 19 * scale, y: 5.5 * scale))
                path.addLine(to: CGPoint(x: 19 * scale, y: 15.5 * scale))
                path.addLine(to: CGPoint(x: 11.5 * scale, y: 15.5 * scale))
                path.addLine(to: CGPoint(x: 7.2 * scale, y: 19.5 * scale))
                path.addLine(to: CGPoint(x: 7.2 * scale, y: 15.5 * scale))
                path.addLine(to: CGPoint(x: 5 * scale, y: 15.5 * scale))
                path.closeSubpath()
            }
            ctx.addPath(path)
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineWidth(2.0 * scale)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
            return true
        }
        image.isTemplate = true
        return image
    }

    @objc private func segmentPressed(_ sender: NSButton) {
        guard buttons.indices.contains(sender.tag) else { return }
        let picked = buttons[sender.tag].mode
        mode = picked
        onSelect?(picked)
    }

    @objc private func zoomResetPressed() {
        onResetZoom?()
    }

    private func refreshAccessibility() {
        for entry in buttons {
            entry.button.setAccessibilityValue(entry.mode == mode ? "1" : "0")
            if entry.mode == .comment, commentCount > 0 {
                let noun = commentCount == 1 ? "1 open comment" : "\(commentCount) open comments"
                entry.button.setAccessibilityHelp("\(Self.tooltip(for: entry.mode)). \(noun)")
            } else {
                entry.button.setAccessibilityHelp(Self.tooltip(for: entry.mode))
            }
        }
    }

    private func updateColors() {
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        sliderView.layer?.backgroundColor = AereTheme.Swatch.ink.cgColor(dark: dark)
        for entry in buttons {
            entry.button.contentTintColor = (entry.mode == mode ? AereTheme.Swatch.onInk : AereTheme.Swatch.inkSecondary).resolved(dark: dark)
        }
        modeLabel.textColor = AereTheme.Swatch.ink.resolved(dark: dark)
        zoomButton.contentTintColor = AereTheme.Swatch.inkSecondary.resolved(dark: dark)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
        badgeView.needsDisplay = true
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, alphaValue > 0, let superview else { return nil }
        let local = convert(point, from: superview)
        let capsuleRect = CGRect(x: 0, y: 0, width: max(0, bounds.width - Self.shadowOffset), height: max(0, bounds.height - Self.shadowOffset))
        let radius = capsuleRect.height / 2
        let capsule = CGPath(roundedRect: capsuleRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        guard capsule.contains(local) else { return nil }
        return super.hitTest(point) ?? self
    }

    // Absorb pointer, scroll, and pinch gestures on the capsule chrome so they never leak to the canvas beneath.
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func magnify(with event: NSEvent) {}

    override func layout() {
        super.layout()
        let capsuleHeight = max(0, bounds.height - Self.shadowOffset)
        let buttonY = ((capsuleHeight - Self.iconButtonSize.height) / 2).rounded()
        var x = Self.horizontalPadding
        for (index, entry) in buttons.enumerated() {
            entry.button.frame = NSRect(x: x, y: buttonY, width: Self.iconButtonSize.width, height: Self.iconButtonSize.height)
            x += Self.iconButtonSize.width + (index < buttons.count - 1 ? Self.iconGap : 0)
        }

        if let commentFrame = button(for: .comment)?.frame {
            let badgeSize = badgeView.preferredSize
            badgeView.frame = NSRect(x: (commentFrame.maxX - badgeSize.width + 3).rounded(), y: (commentFrame.minY - 3).rounded(),
                                     width: badgeSize.width, height: badgeSize.height)
        }

        separatorX = x + Self.separatorLead
        let readoutX = separatorX + Self.separatorWidth + Self.separatorTrail
        let zoomWidth = ceil(zoomButton.attributedTitle.size().width) + 2
        if isCompact {
            modeLabel.isHidden = true
            zoomButton.frame = NSRect(x: readoutX, y: ((capsuleHeight - 24) / 2).rounded(), width: zoomWidth, height: 24)
        } else {
            modeLabel.isHidden = false
            let labelSize = modeLabel.attributedStringValue.size()
            let labelWidth = ceil(labelSize.width)
            let labelHeight = ceil(labelSize.height)
            modeLabel.frame = NSRect(x: readoutX, y: ((capsuleHeight - labelHeight) / 2).rounded(), width: labelWidth, height: labelHeight)
            zoomButton.frame = NSRect(x: readoutX + labelWidth + Self.readoutGap, y: ((capsuleHeight - 24) / 2).rounded(), width: zoomWidth, height: 24)
        }

        if let activeFrame = button(for: mode)?.frame {
            let shouldAnimate = hasPlacedSlider && animateSlider && !AereTheme.systemReducesMotion()
            hasPlacedSlider = true
            animateSlider = false
            if shouldAnimate {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = AereMotion.Timing.splitStapleIn
                    ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.18, 0.36, 1)
                    ctx.allowsImplicitAnimation = true
                    sliderView.animator().frame = activeFrame
                }
            } else {
                sliderView.frame = activeFrame
            }
        }
        updateColors()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let capsuleRect = CGRect(x: 0, y: 0, width: max(0, bounds.width - Self.shadowOffset), height: max(0, bounds.height - Self.shadowOffset))
        let radius = capsuleRect.height / 2
        let shadowPath = CGPath(roundedRect: capsuleRect.offsetBy(dx: Self.shadowOffset, dy: Self.shadowOffset), cornerWidth: radius, cornerHeight: radius, transform: nil)
        let ink = AereTheme.Swatch.ink.cgColor(dark: dark)
        let shadowColor = dark ? (ink.copy(alpha: 0.28) ?? ink) : ink
        ScribbleTexture.fillChecker(ctx, area: shadowPath, color: shadowColor, cell: AereTheme.checkerCell)

        let face = CGPath(roundedRect: capsuleRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.addPath(face)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fillPath()

        let strokeRect = capsuleRect.insetBy(dx: 0.95, dy: 0.95)
        let stroke = CGPath(roundedRect: strokeRect, cornerWidth: strokeRect.height / 2, cornerHeight: strokeRect.height / 2, transform: nil)
        ctx.addPath(stroke)
        ctx.setStrokeColor(ink)
        ctx.setLineWidth(1.9)
        ctx.strokePath()

        if separatorX > 0 {
            let lineTop = ((capsuleRect.height - 18) / 2).rounded()
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
            ctx.fill(CGRect(x: separatorX, y: lineTop, width: Self.separatorWidth, height: 18))
        }
    }
}

/// Minimal page tab strip shown directly under the toolbar when a design's `design.json` defines >= 2 `"pages"`.
final class ArtifactPageTabsView: FlippedDrawnView {
    private var pages: [String] = []
    private var active: String?
    private var buttons: [(page: String, button: NSButton)] = []
    var onSelect: ((String) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.artifact.pages", label: "Canvas pages")
        setAccessibilityRole(.tabGroup)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(pages: [String], active: String?) {
        let changedPages = self.pages != pages
        self.pages = pages
        self.active = active ?? pages.first
        if changedPages {
            buttons.forEach { $0.button.removeFromSuperview() }
            buttons = pages.enumerated().map { index, name in
                let button = NSButton(title: name, target: self, action: #selector(tabPressed(_:)))
                button.isBordered = false
                button.setButtonType(.momentaryChange)
                button.font = AereTheme.nsBodyFont(size: 12, weight: .semibold)
                button.tag = index
                ScribbleLabels.identify(button, "aere.artifact.page.\(name)", label: name)
                addSubview(button)
                return (name, button)
            }
        }
        for entry in buttons {
            entry.button.setAccessibilityValue(entry.page == self.active ? "1" : "0")
        }
        needsLayout = true
        needsDisplay = true
    }

    @objc private func tabPressed(_ sender: NSButton) {
        guard buttons.indices.contains(sender.tag) else { return }
        let picked = buttons[sender.tag].page
        guard picked != active else { return }
        active = picked
        for entry in buttons {
            entry.button.setAccessibilityValue(entry.page == picked ? "1" : "0")
        }
        needsDisplay = true
        onSelect?(picked)
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 14
        for entry in buttons {
            let width = ceil(entry.button.attributedTitle.size().width) + 20
            entry.button.frame = NSRect(x: x, y: 4, width: width, height: max(0, bounds.height - 8))
            x += width + 6
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setFillColor(AereTheme.Swatch.paper.cgColor(dark: dark))
        ctx.fill(bounds)
        ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.fill(NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1))
        for entry in buttons {
            let isOn = entry.page == active
            entry.button.contentTintColor = (isOn ? AereTheme.Swatch.ink : AereTheme.Swatch.inkSecondary).resolved(dark: dark)
            if isOn {
                let underline = CGRect(x: entry.button.frame.minX + 8, y: bounds.height - 2.5, width: max(12, entry.button.frame.width - 16), height: 2)
                ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark))
                ctx.addPath(CGPath(roundedRect: underline, cornerWidth: 1, cornerHeight: 1, transform: nil))
                ctx.fillPath()
            }
        }
    }
}
