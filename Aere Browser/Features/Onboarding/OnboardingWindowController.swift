//
//  OnboardingWindowController.swift
//  Aere Browser
//
//  (M8) The onboarding window: the one window type M8 adds. A titled, full-size-content window like the
//  browser's (Scribble traffic lights, hidden standard buttons) holding the canvas, the interactive panels and
//  the bottom bar. It owns the timeline and its clock, the 30 fps tick (only while something moves; a slow
//  tick blinks the caret at rest; nothing at all while the window is occluded, or with a manual clock), the
//  keyboard (Esc skips, Return / → next, ← back, Tab walks the controls), the import runs and applying the
//  Customize choices through Workspace / AereSettings.
//
//  When it finishes (or is skipped) it plays the closing flourish and calls `onFinish`; AereAppController
//  then opens the browser window in the same frame.
//

import AppKit
import Foundation
import os
import UniformTypeIdentifiers

// MARK: - Window

final class OnboardingWindow: NSWindow {
    /// Under tests AppKit's "no responder for this key" beep is counted by AereSound instead of played.
    override func noResponder(for eventSelector: Selector) {
        if AereSound.isSilenced, eventSelector == #selector(NSResponder.keyDown(with:)) {
            AereSound.beep()
            return
        }
        super.noResponder(for: eventSelector)
    }

    /// Tab was used since the last click: focused controls show the red focus loop.
    var isKeyboardNavigating = false
    /// Sees every key-down first; returns true when it handled the key.
    var keyHandler: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            if event.keyCode == 48 { isKeyboardNavigating = true }
            if keyHandler?(event) == true { return }
        } else if event.type == .leftMouseDown {
            isKeyboardNavigating = false
        }
        super.sendEvent(event)
    }
}

// MARK: - Root view

final class OnboardingRootView: NSView {
    let canvas = OnboardingCanvasView(frame: .zero)
    let importPanel = OnboardingImportPanel(frame: .zero)
    let customizePanel = OnboardingCustomizePanel(frame: .zero)
    /// (2026-12-12) The agents step's panel (nil when no feature registered one).
    let agentsStep: OnboardingAgentsStep? = OnboardingAgentsStepFactory.make?()
    let trafficLights = TrafficLightsView(frame: .zero)
    let pointer = OnboardingPointerView(frame: .zero)
    let bar: OnboardingBarView
    let pendingLinkCard: OnboardingNoticeCard
    /// (Learn Aere) Cue's card on the last page.
    let cue = CueCardLayer(frame: .zero)

    init(bar: OnboardingBarView, pendingLinkCard: OnboardingNoticeCard) {
        self.bar = bar
        self.pendingLinkCard = pendingLinkCard
        super.init(frame: NSRect(x: 0, y: 0, width: 1100, height: 720))
        importPanel.isHidden = true
        customizePanel.isHidden = true
        agentsStep?.view.isHidden = true
        pendingLinkCard.isHidden = true
        pointer.isHidden = true
        for view in [canvas, importPanel, customizePanel, bar, pendingLinkCard, trafficLights, pointer] as [NSView] {
            addSubview(view)
        }
        if let agents = agentsStep?.view { addSubview(agents, positioned: .below, relativeTo: bar) }
        addSubview(cue)
        // At the bottom right, over the bar.
        cue.page = { [weak self] in
            guard let self else { return .zero }
            let size = self.cue.cardView?.paperSize ?? .zero
            return NSRect(x: self.bounds.maxX - size.width - 24, y: self.bounds.maxY - OnboardingStage.barHeight - size.height - 64, width: size.width, height: 0)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        canvas.frame = bounds
        pointer.frame = bounds
        cue.frame = bounds
        let stage = OnboardingStage(bounds: bounds)
        let panelRect = stage.rect(CGRect(x: 90, y: 136, width: 1020, height: 560))
        importPanel.frame = panelRect
        customizePanel.frame = stage.rect(CGRect(x: 110, y: 150, width: 980, height: 540))
        agentsStep?.view.frame = stage.rect(CGRect(x: 230, y: 150, width: 740, height: 540))
        bar.frame = NSRect(x: 0, y: bounds.height - OnboardingStage.barHeight, width: bounds.width,
                           height: OnboardingStage.barHeight)
        trafficLights.frame = NSRect(x: 18, y: 14, width: TrafficLightsView.fittingWidth, height: 16)
        let cardWidth: CGFloat = 380
        let height = pendingLinkCard.height(forWidth: cardWidth)
        pendingLinkCard.frame = NSRect(x: bounds.maxX - cardWidth - 18, y: 14, width: cardWidth, height: height)
    }
}

// MARK: - Controller

final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    enum Outcome: Equatable {
        case finished, skipped
    }

    /// System Settings › Privacy & Security › Full Disk Access.
    static let privacySettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    let workspace: Workspace
    let store: AereStore?
    let isReplay: Bool
    let isTesting: Bool
    let clock: OnboardingClock
    let timeline: OnboardingTimeline
    let importSources: ImportSources
    /// The import's progress is shown for at least this long (the bar reads as progress rather than a flash).
    var importPace: TimeInterval
    /// The Space the Customize choices apply to (the first Space; in a replay, the browser's current one).
    let targetSpaceID: UUID
    var onFinish: ((OnboardingWindowController, Outcome) -> Void)?

    // Test hooks: system URLs and default-browser requests are recorded (never acted on) under tests, and the
    // "Import a bookmarks file…" open panel is answered by `importFileResponder` instead of a modal panel.
    private(set) var openedSystemURLs: [URL] = []
    private(set) var defaultBrowserRequests = 0
    var importFileResponder: ((@escaping @MainActor (URL?) -> Void) -> Void)?

    private(set) var detectedBrowsers: [DetectedBrowser]?
    private(set) var importSummaries: [String] = []
    private(set) var lastImportFailure: String?
    private(set) var pendingURLs: [URL] = []
    private(set) var outcome: Outcome?
    private(set) var isComplete = false
    private(set) var artState: OnboardingArtState

    let rootView: OnboardingRootView
    var canvas: OnboardingCanvasView { rootView.canvas }
    var bar: OnboardingBarView { rootView.bar }
    var importPanel: OnboardingImportPanel { rootView.importPanel }
    var customizePanel: OnboardingCustomizePanel { rootView.customizePanel }
    var agentsStep: OnboardingAgentsStep? { rootView.agentsStep }
    /// The agents step is part of the tour: a feature made it and a Customize row asked for it.
    var includesAgentsStep: Bool { agentsStep != nil && customizePanel.extraRows.contains { $0.wantsAgentsStep } }
    /// The scenes of this tour, in order.
    var tourScenes: [OnboardingScene] { OnboardingScene.allCases.filter { $0 != .agents || includesAgentsStep } }
    /// Next pressed on the agents step: it is connecting (Next waits).
    private(set) var isCommittingAgents = false
    /// (Learn Aere) Show Me on Cue's card: the five quick moves come after the setup.
    private(set) var wantsFiveMoves = false
    private var declinedFiveMoves = false
    var onboardingWindow: OnboardingWindow { window as! OnboardingWindow }

    private struct ImportRun {
        enum Result {
            case done(String)
            case denied(BrowserKind)
            case failed(String)
        }
        var source: String
        var start: TimeInterval
        var result: Result?
        /// Imports finished before this one (listed under the progress bar).
        var earlier: [String]
    }

    private var importRun: ImportRun?
    /// Buttons hold their targets weakly; the controller keeps the bar's target alive.
    private let proxy: OnboardingBarProxy
    private var timer: Timer?
    private var timerInterval: TimeInterval = 0
    private var isShutDown = false
    private var settingsObserver: NSObjectProtocol?

    var isImporting: Bool { importRun != nil }
    var targetSpace: Space { workspace.space(targetSpaceID) ?? workspace.defaultSpace }

    init(workspace: Workspace, store: AereStore?, options: AereLaunchOptions, isReplay: Bool, start: OnboardingScene,
         clock: OnboardingClock, targetSpaceID: UUID? = nil, sources: ImportSources? = nil) {
        self.workspace = workspace
        self.store = store
        self.isReplay = isReplay
        self.isTesting = options.isXCTestHost
        self.clock = clock
        self.timeline = OnboardingTimeline(clock: clock, reduceMotion: AereTheme.reduceMotion, start: start)
        self.importSources = sources ?? Self.sources(for: options)
        self.importPace = options.isXCTestHost ? 0 : 1.1
        self.targetSpaceID = targetSpaceID ?? workspace.defaultSpace.id
        let space = workspace.space(targetSpaceID ?? workspace.defaultSpace.id) ?? workspace.defaultSpace
        artState = OnboardingArtState(spaceName: space.name, spaceTheme: space.theme,
                                      profileName: workspace.profile(space.profileID)?.name ?? "",
                                      searchEngine: AereSettings.shared.searchEngine)

        let proxy = OnboardingBarProxy()
        self.proxy = proxy
        let bar = OnboardingBarView(target: proxy, skip: #selector(OnboardingBarProxy.skip),
                                    back: #selector(OnboardingBarProxy.back), next: #selector(OnboardingBarProxy.next))
        let openNow = OnboardingButton.labelled("Open It Now", identifier: "aere.onboarding.openPendingLinkButton", style: .primary,
                                            target: proxy, action: #selector(OnboardingBarProxy.skip))
        let card = OnboardingNoticeCard(identifier: "aere.onboarding.pendingLinkBanner", title: "A link is waiting",
                                        message: "", buttons: [openNow])
        rootView = OnboardingRootView(bar: bar, pendingLinkCard: card)

        let window = OnboardingWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
                                      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                      backing: .buffered, defer: false)
        window.title = "Welcome to Aere"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 900, height: 620)
        window.backgroundColor = AereTheme.Swatch.paper.nsColor
        window.autorecalculatesKeyViewLoop = true
        window.identifier = NSUserInterfaceItemIdentifier("aere.onboardingWindow")
        window.setAccessibilityIdentifier("aere.onboardingWindow")
        if options.isXCTestHost { window.animationBehavior = .none }
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(kind)?.isHidden = true
        }
        window.contentView = rootView
        super.init(window: window)
        proxy.owner = self
        window.delegate = self
        window.keyHandler = { [weak self] event in self?.handleKey(event) ?? false }
        window.initialFirstResponder = bar.nextButton
        window.makeFirstResponder(bar.nextButton)

        canvas.timeline = timeline
        canvas.artState = artState
        wirePanels()
        settingsObserver = NotificationCenter.default.addObserver(forName: AereSettings.didChangeNotification, object: nil,
                                                                  queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.settingsDidChange() }
        }
        sceneDidChange()
        detectBrowsers()
        updateTimer()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Where the importer looks (only browsers whose app is installed are offered, and Arc from what it left behind): `--import-home=<path>` (tests and the demo); the real home folder in the app;
    /// under the test host without `--import-home` a folder that doesn't exist, so tests can never read the
    /// user's real browser data.
    static func sources(for options: AereLaunchOptions) -> ImportSources {
        if let home = options.importHome {
            // With an install list the fixture acts like a real Mac.
            let installed = options.importInstalledApps
            return ImportSources(home: home, appLocator: { identifier in
                installed.contains(identifier)
                    ? home.appendingPathComponent("Applications/\(identifier).app", isDirectory: true) : nil
            }, requiresInstalledApp: !installed.isEmpty)
        }
        if options.isXCTestHost {
            return ImportSources(home: URL(fileURLWithPath: "/tmp/aere-no-import-home-\(options.storageID)", isDirectory: true),
                                 appLocator: { _ in nil })
        }
        // The Applications folders are scanned at most once per import panel, and only if Launch Services misses.
        let scanned = OSAllocatedUnfairLock<[String: URL]?>(initialState: nil)
        return ImportSources.live(appLocator: { identifier in
            if let app = InstalledApps.usable(NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier)) {
                return app
            }
            return scanned.withLock { apps in
                if apps == nil { apps = InstalledApps.inApplicationsFolders() }
                return apps?[identifier]
            }
        })
    }

    /// Stops the tick and forgets the callbacks (test teardown, app quit).
    func shutDown() {
        isShutDown = true
        onFinish = nil
        timer?.invalidate()
        timer = nil
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        settingsObserver = nil
    }

    // MARK: Navigation

    func next() {
        guard outcome == nil, !isCommittingAgents else { return }
        if timeline.scene == .done {
            finish(.finished)
            return
        }
        if timeline.scene == .agents, let agentsStep {
            // Connect what was picked first; the tour moves on when that's done.
            isCommittingAgents = true
            bar.setNextTitle("Connecting…")
            bar.nextButton.isEnabled = false
            agentsStep.commit { [weak self] in
                guard let self else { return }
                self.isCommittingAgents = false
                self.bar.nextButton.isEnabled = true
                guard self.outcome == nil, self.timeline.scene == .agents else { return }
                self.timeline.next()
                self.sceneDidChange()
            }
            return
        }
        if timeline.scene == .customize, !includesAgentsStep {
            timeline.go(to: .done)
        } else {
            timeline.next()
        }
        sceneDidChange()
    }

    func back() {
        guard outcome == nil, !isCommittingAgents else { return }
        if timeline.scene == .done, !includesAgentsStep {
            timeline.go(to: .customize)
        } else {
            guard timeline.back() else { return }
        }
        sceneDidChange()
    }

    func go(to scene: OnboardingScene) {
        guard outcome == nil else { return }
        timeline.go(to: scene)
        sceneDidChange()
    }

    func skip() { finish(.skipped) }

    /// Plays the closing flourish, then calls `onFinish`.
    func finish(_ outcome: Outcome) {
        guard self.outcome == nil else { return }
        self.outcome = outcome
        window?.makeFirstResponder(nil)
        timeline.beginExit()
        tick()
    }

    private func sceneDidChange() {
        let scene = timeline.scene
        bar.setNextTitle(scene == .welcome ? "Get Started" : scene == .done ? "Start Browsing" : "Next")
        bar.backButton.isHidden = scene == .welcome
        bar.progress.scenes = tourScenes
        bar.progress.current = scene
        bar.progress.visited = timeline.visited
        canvas.setAccessibilityValue(scene.id)
        if scene == .done { canvas.artState = artState }
        if scene == .customize { refreshCustomize() }
        if scene == .agents { agentsStep?.willShow() }
        if let first = window?.firstResponder as? NSView, first.isHiddenOrHasHiddenAncestor || first is NSTextView {
            window?.makeFirstResponder(bar.nextButton)
        }
        tick()
    }

    /// Shows the panels once the scene has settled, hides them during wipes and the closing flourish.
    private func syncChrome() {
        let exiting = timeline.exitProgress != nil
        let settled = timeline.transitionProgress == nil
        let ready = !exiting && settled && (timeline.reduceMotion || timeline.localTime >= 0.8)
        setHidden(importPanel, !(ready && timeline.scene == .importData))
        setHidden(customizePanel, !(ready && timeline.scene == .customize))
        if let agents = agentsStep?.view { setHidden(agents, !(ready && timeline.scene == .agents)) }
        syncCue(ready && timeline.scene == .done)
        setHidden(bar, exiting)
        setHidden(rootView.pendingLinkCard, exiting || pendingURLs.isEmpty)
    }

    /// (Learn Aere) "Five quick moves?" on the last page, once it has settled. It never takes the keyboard: Return still
    /// starts browsing.
    private func syncCue(_ isWanted: Bool) {
        let cue = rootView.cue
        guard isWanted, !declinedFiveMoves else {
            if cue.isShowing, !isWanted { cue.clear() }
            return
        }
        guard !cue.isShowing else { return }
        cue.onGo = { [weak self] in
            self?.wantsFiveMoves = true
            self?.finish(.finished)
        }
        let later: () -> Void = { [weak self] in
            self?.declinedFiveMoves = true
            self?.rootView.cue.leave()
        }
        cue.onOther = later
        cue.onClose = later
        cue.show(CueCard(title: AereAppController.shared.canPractiseSorting ? "Five quick moves?" : "Four quick moves?", text: "About a minute, in a practice Space. None of your own tabs are touched.",
                         button: "Show Me", other: "Maybe Later"))
    }

    private func setHidden(_ view: NSView, _ hidden: Bool) {
        guard view.isHidden != hidden else { return }
        if hidden, let responder = window?.firstResponder as? NSView, responder.isDescendant(of: view) {
            window?.makeFirstResponder(nil)
        }
        view.isHidden = hidden
        if !hidden { view.needsLayout = true }
    }

    // MARK: Clock and drawing

    /// Moves a manual clock forward and draws (tests and the demo recorder). No-op with the live clock.
    func advance(by seconds: TimeInterval) {
        guard let manual = clock as? ManualOnboardingClock else { return }
        manual.advance(by: seconds)
        tick()
    }

    /// (First Ink) The welcome page's mark in screen coordinates, where the first-launch overlay lands it.
    func welcomeMarkScreenRect() -> CGRect? {
        guard let window else { return nil }
        // The window hasn't been shown yet, so ask for the layout that sizes the canvas.
        window.contentView?.needsLayout = true
        window.contentView?.layoutSubtreeIfNeeded()
        guard canvas.bounds.width > 200, canvas.bounds.height > 200 else { return nil }
        let stage = OnboardingStage(bounds: canvas.bounds)
        let rect = canvas.convert(stage.rect(OnboardingArt.markRect), to: nil)
        return window.convertToScreen(rect)
    }

    /// (First Ink) The overlay has drawn the welcome mark: carry on from that frame (or from the start if skipped).
    func beginAfterFirstInk(skipped: Bool) {
        if timeline.scene == .welcome { timeline.advanceScene(to: skipped ? 0 : FirstInkTimeline.welcomeHandoff) }
        canvas.needsDisplay = true
        updateTimer()
    }

    func tick() {
        guard !isShutDown else { return }
        syncChrome()
        refreshImportStatus()
        canvas.needsDisplay = true
        if let exit = timeline.exitProgress, exit >= 1 {
            complete()
            return
        }
        updateTimer()
    }

    private func complete() {
        guard !isComplete else { return }
        isComplete = true
        timer?.invalidate()
        timer = nil
        onFinish?(self, outcome ?? .finished)
    }

    /// 30 fps while anything moves, a slow tick at rest (the caret blinks), nothing while the window is hidden
    /// or occluded, under Reduce Motion at rest, or with a manual clock.
    private func updateTimer() {
        guard !isShutDown, !(clock is ManualOnboardingClock) else {
            timer?.invalidate()
            timer = nil
            return
        }
        let visible = isTesting || (window?.occlusionState.contains(.visible) ?? false)
        let busy = timeline.isAnimating || importRun != nil || outcome != nil
        let wanted: TimeInterval? = !visible ? nil : busy ? 1.0 / 30 : (timeline.reduceMotion ? nil : 0.265)
        guard wanted != (timer == nil ? nil : timerInterval) else { return }
        timer?.invalidate()
        timer = nil
        guard let wanted else { return }
        timerInterval = wanted
        let timer = Timer(timeInterval: wanted, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        updateTimer()
        if window?.occlusionState.contains(.visible) == true { canvas.needsDisplay = true }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // The close light skips (with the flourish); the window closes itself when that ends.
        if outcome == nil {
            skip()
            return false
        }
        return isComplete
    }

    // MARK: Keyboard

    /// Tab order: every visible focusable control, top to bottom then left to right (stage panels first, bar
    /// last). Done by hand rather than `selectNextKeyView`: AppKit only builds the key-view loop for a window that
    /// has been key, and under the test host (and for an onboarding window opened behind others) it never is.
    func focusableViews() -> [NSView] {
        var found: [NSView] = []
        func walk(_ view: NSView) {
            guard !view.isHidden else { return }
            if view !== rootView, view.canBecomeKeyView, view.acceptsFirstResponder { found.append(view) }
            if view is NSTextField { return }
            view.subviews.forEach(walk)
        }
        walk(rootView)
        func key(_ view: NSView) -> (CGFloat, CGFloat) {
            let frame = view.convert(view.bounds, to: nil)
            return ((-frame.maxY / 8).rounded(), frame.minX)
        }
        return found.sorted { key($0) < key($1) }
    }

    private func moveFocus(forward: Bool) {
        guard let window else { return }
        let views = focusableViews()
        guard !views.isEmpty else { return }
        var current: NSView? = window.firstResponder as? NSView
        if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor {
            current = editor.delegate as? NSView
        }
        let index = current.flatMap { view in views.firstIndex { $0 === view } }
        let next: Int
        if let index { next = (index + (forward ? 1 : views.count - 1)) % views.count } else { next = forward ? 0 : views.count - 1 }
        window.makeFirstResponder(views[next])
        views.forEach { $0.needsDisplay = true }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard outcome == nil else { return false }
        if event.keyCode == 48, modifiers.isSubset(of: .shift) {  // Tab / Shift-Tab walk the key-view loop
            moveFocus(forward: !modifiers.contains(.shift))
            return true
        }
        guard modifiers.isEmpty else { return false }
        let editing = window?.firstResponder is NSTextView
        switch event.keyCode {
        case 53:  // Esc
            skip()
            return true
        case 36, 76:  // Return, Enter
            if editing {
                window?.makeFirstResponder(bar.nextButton)
                return true
            }
            if window?.firstResponder is NSButton, onboardingWindow.isKeyboardNavigating { return false }
            next()
            return true
        case 124 where !editing:  // →
            next()
            return true
        case 123 where !editing:  // ←
            back()
            return true
        default:
            return false
        }
    }

    // MARK: Pending links

    /// A link that arrived while first-run onboarding is up: it opens when onboarding ends; the card offers to
    /// skip now.
    func queue(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        pendingURLs.append(contentsOf: urls)
        let host = pendingURLs.last?.host() ?? "A link"
        rootView.pendingLinkCard.message = pendingURLs.count == 1
            ? "\(host) opens as soon as you finish."
            : "\(pendingURLs.count) links open as soon as you finish."
        rootView.needsLayout = true
        tick()
    }

    // MARK: Import

    private func detectBrowsers() {
        let sources = importSources
        Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { BrowserImporter.detect(sources) }.value
            self?.didDetect(found)
        }
    }

    private func didDetect(_ browsers: [DetectedBrowser]) {
        guard !isShutDown else { return }
        detectedBrowsers = browsers
        artState.importBrowsers = browsers.map(\.kind)
        canvas.artState = artState
        var icons: [BrowserKind: NSImage] = [:]
        for browser in browsers {
            if let app = browser.appURL { icons[browser.kind] = NSWorkspace.shared.icon(forFile: app.path) }
        }
        importPanel.setBrowsers(browsers, icons: icons)
    }

    private func wirePanels() {
        for row in customizePanel.extraRows {
            row.onChange = { [weak self] in
                guard let self else { return }
                self.bar.progress.scenes = self.tourScenes
            }
        }
        bar.progress.scenes = tourScenes
        importPanel.onImport = { [weak self] browser, profileID in self?.importBrowser(browser, profileID: profileID) }
        importPanel.onImportFile = { [weak self] in self?.chooseBookmarksFile() }
        importPanel.onOpenPrivacySettings = { [weak self] in self?.openSystemURL(Self.privacySettingsURL) }

        customizePanel.onSpaceName = { [weak self] name in self?.renameSpace(name) }
        customizePanel.onSpaceTheme = { [weak self] theme in self?.recolourSpace(theme) }
        customizePanel.onProfileName = { [weak self] name in self?.renameProfile(name) }
        customizePanel.onSearchEngine = { engine in AereSettings.shared.setSearchEngine(engine) }
        customizePanel.onContentBlocking = { [weak self] on in self?.setContentBlocking(on) }
        customizePanel.onFilterLists = { [weak self] on in
            self?.workspace.contentBlocking?.setFilterListsEnabled(on)
            self?.refreshCustomize()
        }
        customizePanel.onSearchSuggestions = { on in AereSettings.shared.setSearchSuggestionsEnabled(on) }
        customizePanel.onAIEnabled = { on in AereSettings.shared.setAIEnabled(on) }
        customizePanel.onDefaultBrowser = { [weak self] in self?.requestDefaultBrowser() }
    }

    func importBrowser(_ browser: DetectedBrowser, profileID: String?) {
        // (Import test 2026-12-19) Found while macOS kept its folder private (no profiles then): read them now, so the
        // folder name and the re-import key match a browser whose profiles were readable from the start.
        var browser = browser
        if browser.profiles.isEmpty { browser.profiles = BrowserImporter.profiles(of: browser.kind, at: browser.dataURL) }
        // (K4) One "From Chrome" folder and one set of Spaces per browser profile: the first profile keeps the plain
        // name, another gets its name added ("From Chrome (Work)"), so two profiles never merge into each other.
        let profile = profileID.flatMap { id in browser.profiles.first { $0.id == id } } ?? browser.profiles.first
        let isFirst = profile == nil || profile?.id == browser.profiles.first?.id
        let folderName = isFirst ? "From \(browser.kind.displayName)"
            : "From \(browser.kind.displayName) (\(String(Workspace.cleanedName(profile?.name ?? "").prefix(30))))"
        runImport(source: browser.kind.displayName, folderName: folderName,
                  sourceKey: "\(browser.kind.rawValue)/\(profile?.id ?? "")") { [browser] in
            try BrowserImporter.load(browser, profileID: profileID)
        }
    }

    func importBookmarksFile(_ url: URL) {
        // (Beta 26 review) Each file is its own source (by its path): importing the same file again reuses its folder,
        // another file gets its own ("Imported Bookmarks 2") instead of merging into the first.
        let key = "file/" + url.standardizedFileURL.resolvingSymlinksInPath().path
        runImport(source: url.lastPathComponent, folderName: "Imported Bookmarks", sourceKey: key) {
            try BrowserImporter.loadBookmarksFile(url)
        }
    }

    private func chooseBookmarksFile() {
        let handle: @MainActor (URL?) -> Void = { [weak self] url in
            if let url { self?.importBookmarksFile(url) }
        }
        if let responder = importFileResponder {
            responder(handle)
            return
        }
        guard !isTesting, let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.html]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a bookmarks file exported from another browser (an .html file)."
        panel.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated { handle(response == .OK ? panel.url : nil) }
        }
    }

    private func runImport(source: String, folderName: String, sourceKey: String,
                           load: @escaping @Sendable () throws -> BrowserImportPayload) {
        guard importRun == nil, outcome == nil else { return }
        importRun = ImportRun(source: source, start: clock.now, result: nil, earlier: importSummaries)
        lastImportFailure = nil
        importPanel.isBusy = true
        importPanel.hidePermissionCard()
        tick()
        Task { [weak self] in
            let result: Result<BrowserImportPayload, BrowserImportError> = await Task.detached(priority: .userInitiated) {
                do {
                    return .success(try load())
                } catch let error as BrowserImportError {
                    return .failure(error)
                } catch {
                    return .failure(.unreadable(source))
                }
            }.value
            await self?.finishImport(result, folderName: folderName, sourceKey: sourceKey)
        }
    }

    private func finishImport(_ result: Result<BrowserImportPayload, BrowserImportError>, folderName: String,
                              sourceKey: String) async {
        guard !isShutDown, importRun != nil else { return }
        let outcome: ImportRun.Result
        switch result {
        case .success(let payload):
            outcome = .done(await apply(payload, folderName: folderName, sourceKey: sourceKey))
        case .failure(.permissionDenied(let kind)):
            outcome = .denied(kind)
        case .failure(let error):
            outcome = .failed(error.errorDescription ?? "Aere couldn't import that.")
        }
        importRun?.result = outcome
        tick()
    }

    /// Hands an import to the Workspace (bookmarks folder, Arc Spaces and Favorites) and the store (history), on the main
    /// actor; returns the summary line. (K4) Importing the same browser again adds only what is missing (see
    /// `Workspace.importBookmarks` / `mergeImportedSpaces`, `AereStore.importHistoryCounting`) and the summary says
    /// what was new and what was already here.
    private func apply(_ payload: BrowserImportPayload, folderName: String, sourceKey: String) async -> String {
        let space = targetSpace
        let spaces = workspace.mergeImportedSpaces(payload.spaces, profileID: space.profileID, source: sourceKey)
        let favorites = workspace.importFavorites(payload.favorites, profileID: space.profileID)
        var bookmarks = Workspace.ImportCounts()
        if !payload.bookmarks.isEmpty {
            bookmarks = workspace.importBookmarks(payload.bookmarks, folderName: folderName,
                                                  source: sourceKey, into: space).counts
        }
        var history = Workspace.ImportCounts()
        if !payload.history.isEmpty {
            history = await store?.importHistoryCounting(profileID: space.profileID, entries: payload.history)
                ?? Workspace.ImportCounts()
        }
        if let engine = payload.searchEngine { AereSettings.shared.setSearchEngine(engine) }
        let summary = Self.summary(source: payload.source, newSpaces: spaces.made.count, keptSpaces: spaces.reused.count,
                                   pinnedInNew: spaces.pinnedInNew, pinned: spaces.pinned, favorites: favorites,
                                   bookmarks: bookmarks, history: history, leftOut: Self.leftOut(payload), unread: payload.problems)
        importSummaries.append(summary)
        artState.summary.append("\(payload.source) imported")
        canvas.artState = artState
        return summary
    }

    /// "1 bookmark", "1,234 bookmarks": a summary phrase's count.
    private static func count(_ n: Int, _ one: String, _ many: String) -> String {
        "\(n.formatted(.number.grouping(.automatic))) \(n == 1 ? one : many)"
    }

    /// (K4) "Imported 1 bookmark from Chrome. Already here: 2 bookmarks and 4 history entries." — what was added,
    /// then what was skipped because Aere had it; "Nothing new to import from Chrome." when nothing was added.
    static func summary(source: String, newSpaces: Int, keptSpaces: Int, pinnedInNew: Int, pinned: Workspace.ImportCounts,
                        favorites: Workspace.ImportCounts, bookmarks: Workspace.ImportCounts, history: Workspace.ImportCounts,
                        leftOut: [String] = [], unread: [String] = []) -> String {
        func list(_ parts: [String]) -> String {
            guard let last = parts.last else { return "" }
            return parts.count == 1 ? last : parts.dropLast().joined(separator: ", ") + " and " + last
        }
        var added: [String] = []
        if newSpaces > 0 {
            added.append(count(newSpaces, "Space", "Spaces")
                + (pinnedInNew > 0 ? " with \(count(pinnedInNew, "pinned tab", "pinned tabs"))" : ""))
        }
        // Pinned tabs put back into Spaces an earlier import made.
        let restored = pinned.added - pinnedInNew
        if restored > 0 { added.append(count(restored, "pinned tab", "pinned tabs")) }
        if favorites.added > 0 { added.append(count(favorites.added, "favorite", "favorites")) }
        if bookmarks.added > 0 { added.append(count(bookmarks.added, "bookmark", "bookmarks")) }
        if history.added > 0 { added.append(count(history.added, "history entry", "history entries")) }
        var kept: [String] = []
        if keptSpaces > 0 { kept.append(count(keptSpaces, "Space", "Spaces")) }
        if pinned.existing > 0 { kept.append(count(pinned.existing, "pinned tab", "pinned tabs")) }
        if favorites.existing > 0 { kept.append(count(favorites.existing, "favorite", "favorites")) }
        if bookmarks.existing > 0 { kept.append(count(bookmarks.existing, "bookmark", "bookmarks")) }
        if history.existing > 0 { kept.append(count(history.existing, "history entry", "history entries")) }
        var line = added.isEmpty ? "Nothing new to import from \(source)." : "Imported \(list(added)) from \(source)."
        if !kept.isEmpty { line += " Already here: \(list(kept))." }
        // (Import test 2026-12-19) What stayed behind is said, never dropped silently.
        if !leftOut.isEmpty { line += " Left in \(source): \(list(leftOut))." }
        if !unread.isEmpty { line += " Aere couldn\u{2019}t read \(list(unread))." }
        return line
    }

    /// The parts of `payload` the import left in the other browser, as summary phrases.
    static func leftOut(_ payload: BrowserImportPayload) -> [String] {
        var parts: [String] = []
        if payload.historyLeftOut > 0 {
            parts.append(count(payload.historyLeftOut, "older history entry", "older history entries"))
        }
        if payload.bookmarksPastLimit > 0 {
            parts.append(count(payload.bookmarksPastLimit, "bookmark", "bookmarks")
                + " past the first \(BrowserImporter.bookmarkLimit.formatted(.number.grouping(.automatic)))")
        }
        if payload.tabsLeftOut > 0 {
            parts.append(count(payload.tabsLeftOut, "open tab", "open tabs")
                + " past the first \(BrowserImportFormats.maxTabs.formatted(.number.grouping(.automatic)))")
        }
        if payload.nonWebBookmarksLeftOut > 0 {
            parts.append(count(payload.nonWebBookmarksLeftOut, "bookmark that isn't a web page", "bookmarks that aren't web pages"))
        }
        if payload.bookmarksLocked {
            parts.append("\(payload.olderBookmarksRead ? "newer" : "the") bookmarks (\(payload.source) keeps them encrypted)")
        }
        if payload.tabsLocked {
            parts.append("the open tabs (\(payload.source) keeps them encrypted)")
        }
        return parts
    }

    private func refreshImportStatus() {
        guard let run = importRun else { return }
        let elapsed = clock.now - run.start
        if let result = run.result, elapsed >= importPace {
            importRun = nil
            importPanel.isBusy = false
            switch result {
            case .done(let summary):
                importPanel.status.earlier = run.earlier
                importPanel.status.state = .done(summary)
            case .denied(let kind):
                importPanel.showPermissionCard(for: kind)
                lastImportFailure = BrowserImportError.permissionDenied(kind).errorDescription
            case .failed(let message):
                importPanel.status.state = .failed(message)
                lastImportFailure = message
            }
            return
        }
        let progress = importPace > 0 ? min(run.result == nil ? 0.9 : 1, elapsed / importPace) : (run.result == nil ? 0.3 : 1)
        importPanel.status.earlier = run.earlier
        importPanel.status.state = .running(source: run.source, progress: progress)
    }

    func openSystemURL(_ url: URL) {
        openedSystemURLs.append(url)
        guard !isTesting else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: Customize

    private func refreshCustomize() {
        customizePanel.configure(state: artState,
                                 contentBlocking: workspace.contentBlocking?.isEnabled(inSpace: targetSpaceID) ?? true,
                                 filterLists: workspace.contentBlocking?.filterListsEnabled ?? false,
                                 searchSuggestions: AereSettings.shared.searchSuggestionsEnabled,
                                 aiEnabled: AereSettings.shared.aiEnabled)
    }

    private func pushState() {
        let space = targetSpace
        artState.spaceName = space.name
        artState.spaceTheme = space.theme
        artState.profileName = workspace.profile(space.profileID)?.name ?? artState.profileName
        artState.searchEngine = AereSettings.shared.searchEngine
        canvas.artState = artState
        refreshCustomize()
    }

    private func renameSpace(_ name: String) {
        let space = targetSpace
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != space.name else { return }
        try? workspace.updateSpace(space.id, name: trimmed, theme: space.theme, profileID: space.profileID)
        pushState()
    }

    private func recolourSpace(_ theme: SpaceTheme) {
        let space = targetSpace
        guard theme != space.theme else { return }
        try? workspace.updateSpace(space.id, name: space.name, theme: theme, profileID: space.profileID)
        pushState()
    }

    private func renameProfile(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != workspace.profile(targetSpace.profileID)?.name else { return }
        try? workspace.renameProfile(targetSpace.profileID, to: trimmed)
        pushState()
    }

    private func setContentBlocking(_ on: Bool) {
        guard let settings = workspace.contentBlocking else { return }
        settings.setEnabledEverywhere(on, spaces: workspace.spaces.map(\.id))
        // (M9) The lists only make sense with blocking on.
        if !on { settings.setFilterListsEnabled(false) }
        refreshCustomize()
    }

    private func settingsDidChange() {
        let reduce = AereTheme.reduceMotion
        if timeline.reduceMotion != reduce { timeline.reduceMotion = reduce }
        pushState()
        tick()
    }

    /// Asks macOS (through AereAppController) to make Aere the default browser; macOS shows its own
    /// confirmation. Recorded, never sent, under tests.
    func requestDefaultBrowser() {
        defaultBrowserRequests += 1
        customizePanel.defaultBrowserNote.stringValue = AereBuildIdentity.current.isDev
            ? "Asked macOS to make Aere Browser Dev the default. Confirm in its dialog."
            : "Asked macOS to make Aere your default browser. Confirm in its dialog."
        customizePanel.defaultBrowserButton.setAccessibilityValue("requested")
        AereAppController.shared.requestDefaultBrowser()
    }
}

/// The bar's buttons target this small object (so the views can be built before `self` exists in `init`).
final class OnboardingBarProxy: NSObject {
    weak var owner: OnboardingWindowController?

    @objc func skip() { owner?.skip() }
    @objc func back() { owner?.back() }
    @objc func next() { owner?.next() }
}
