//
//  ArtifactPresenter.swift
//  Aere Browser
//
//  Slides shown to a room (docs/features/designs.md): one at a time on the whole screen their window is on, each the real page it is in the
//  sandbox. The arrow keys, space, Page Up and Down (what a clicker sends) and a click turn them; Escape ends it, back at the slide it ended on.
//

import AppKit
import WebKit

@MainActor
final class ArtifactPresenter {
    /// The one that is going on.
    private(set) static var current: ArtifactPresenter?

    let window: ArtifactPresenterWindow
    let surface = ArtifactSurfaceView(frame: .zero)
    private(set) var file: String
    private let artifactID: UUID
    private let version: Int
    private let files: [String]
    private let done: (String) -> Void
    private weak var owner: NSWindow?
    private let before: NSApplication.PresentationOptions
    private var isAwake: NSObjectProtocol?
    private var watching: [NSObjectProtocol] = []

    private static var isTesting: Bool { AereLaunchOptions.current.isXCTestHost }

    /// `files`: the slides in their order. `done`: with the one it ended on.
    static func start(_ id: UUID, version: Int, files: [String], at file: String, over window: NSWindow?, done: @escaping (String) -> Void) {
        current?.end()
        guard let screen = window?.screen ?? NSScreen.main else { return }
        current = ArtifactPresenter(id, version, files, file, screen, done)
        current?.owner = window
    }

    private init(_ id: UUID, _ version: Int, _ files: [String], _ file: String, _ screen: NSScreen, _ done: @escaping (String) -> Void) {
        (artifactID, self.version, self.files, self.file, self.done) = (id, version, files, file, done)
        before = NSApp.presentationOptions
        window = ArtifactPresenterWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        window.animationBehavior = .none
        window.collectionBehavior = [.fullScreenAuxiliary, .canJoinAllSpaces]
        window.title = AereArtifacts.artifact(id)?.title ?? ""
        let stage = ArtifactPresenterStage(surface: surface)
        window.contentView = stage
        window.setFrame(screen.frame, display: false)
        surface.layoutWidth = ArtifactPresenterStage.slide.width
        surface.fillsWidth = true
        surface.onPlayed = { [weak self] in self?.file = $0 }
        window.onKey = { [weak self] in self?.pressed($0) ?? false }
        window.onClick = { [weak self] in self?.clicked($0) }
        surface.show(id, version: version, playing: file)
        isAwake = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .userInitiated], reason: "Presenting slides")
        let center = NotificationCenter.default
        // (Another app in front, or the screen gone or of another size: it ends, and doesn't come back over what the person does next.)
        watching.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.end() } })
        let covered = screen.frame
        watching.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            // (macOS says this, too, when the Dock and the menu bar go.)
            MainActor.assumeIsolated { if !NSScreen.screens.contains(where: { $0.frame == covered }) { self?.end() } }
        })
        guard !Self.isTesting else { window.orderFrontRegardless(); return }
        // (In a full-screen Space macOS has put them away already, and takes no word on it.)
        if !before.contains(.fullScreen) { NSApp.presentationOptions = [.hideDock, .hideMenuBar] }
        window.alphaValue = 0
        window.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = AereTheme.reduceMotion ? 0 : AereMotion.Timing.toastFade
            window.animator().alphaValue = 1
        }
    }

    func end() {
        guard Self.current === self else { return }
        Self.current = nil
        watching.forEach(NotificationCenter.default.removeObserver)
        watching = []
        if let isAwake { ProcessInfo.processInfo.endActivity(isAwake) }
        isAwake = nil
        if !Self.isTesting, !before.contains(.fullScreen) { NSApp.presentationOptions = before }
        NSCursor.setHiddenUntilMouseMoves(false)
        surface.close()
        window.orderOut(nil)
        if NSApp.isActive, !Self.isTesting { owner?.makeKey() }
        done(file)
    }

    // MARK: Turning

    /// (Past the last one, or before the first: it stays.)
    func turn(_ by: Int) { go((files.firstIndex(of: file) ?? 0) + by) }

    private func go(_ index: Int) {
        guard files.indices.contains(index), files[index] != file else { return }
        file = files[index]
        surface.show(artifactID, version: version, keepingScroll: true, playing: file)
    }

    /// Whether the key was one of ours; the slide gets any other.
    private func pressed(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty, let key = event.specialKey ?? .init(event) else { return false }
        switch key {
        case .rightArrow, .downArrow, .pageDown, .carriageReturn, .enter, .space: turn(event.modifierFlags.contains(.shift) && key == .space ? -1 : 1)
        case .leftArrow, .upArrow, .pageUp, .delete: turn(-1)
        case .home: go(0)
        case .end: go(files.count - 1)
        case .escape: end()
        default: return false
        }
        NSCursor.setHiddenUntilMouseMoves(true)
        return true
    }

    /// A click on something of the slide's is the slide's; anywhere else it goes on.
    private func clicked(_ event: NSEvent) {
        guard let view = surface.webView, view.pageZoom > 0 else { return }
        let from = file, at = view.convert(event.locationInWindow, from: nil), zoom = view.pageZoom
        guard view.bounds.contains(at) else { return turn(1) }
        let y = view.isFlipped ? at.y : view.bounds.height - at.y
        let script = "!!document.elementFromPoint(\(at.x / zoom), \(y / zoom))?.closest('a, button, input, select, textarea, label, summary, video, audio, iframe, [onclick], [role=button], [data-goes-to]')"
        view.evaluateJavaScript(script, in: nil, in: ArtifactPageWatcher.world) { [weak self] found in
            guard let self, self.file == from, (try? found.get()) as? Bool == false else { return }
            self.turn(1)
        }
    }
}

private extension NSEvent.SpecialKey {
    static let space = Self(rawValue: 0x20), escape = Self(rawValue: 0x1B)

    init?(_ event: NSEvent) {
        guard let character = event.charactersIgnoringModifiers?.unicodeScalars.first, [0x20, 0x1B].contains(character.value) else { return nil }
        self.init(rawValue: Int(character.value))
    }
}

/// Hears the keys and clicks before the page does.
final class ArtifactPresenterWindow: NSWindow {
    var onKey: ((NSEvent) -> Bool)?
    var onClick: ((NSEvent) -> Void)?
    private var pressedAt: NSPoint?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    // (Page Up and Page Down come this way, and the page would keep them.)
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        onKey?(event) == true || super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKey?(event) == true { return }
        super.sendEvent(event)
        if event.type == .leftMouseDown { pressedAt = event.locationInWindow }
        if event.type == .leftMouseUp, let down = pressedAt {
            pressedAt = nil
            // (Not where words were marked.)
            if hypot(down.x - event.locationInWindow.x, down.y - event.locationInWindow.y) < 4 { onClick?(event) }
        }
    }

    override func cancelOperation(_ sender: Any?) {}
}

/// The slide as large as it fits, on black.
final class ArtifactPresenterStage: NSView {
    static let slide = CGSize(width: 1_280, height: 720)
    private let surface: ArtifactSurfaceView

    init(surface: ArtifactSurfaceView) {
        self.surface = surface
        super.init(frame: .zero)
        addSubview(surface)
        ScribbleLabels.identify(self, "aere.artifact.presenter", label: "Slides")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) isn't used") }

    override func layout() {
        super.layout()
        let scale = min(bounds.width / Self.slide.width, bounds.height / Self.slide.height)
        let size = CGSize(width: (Self.slide.width * scale).rounded(), height: (Self.slide.height * scale).rounded())
        surface.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
    }
}
