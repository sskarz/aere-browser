//
//  ScreenPanel.swift
//  Aere Browser
//
//  (Screen and terminal, 2026-12-29) Another Mac's screen, on that Mac's own page beside its terminals: as large as fits, closer with a pinch.
//  What stands in the way of it (no connection, a yes that is needed there, a locked screen) shows in its place, as for a terminal.
//
//    `aere.screen.panel`, `aere.screen.words`, `aere.screen.button`
//

import AereAgentKit
import AppKit
import AVFoundation
import SwiftUI

final class ScreenPanel: FlippedDrawnView {
    let machine: UUID
    private let access: MachineAccess
    private(set) lazy var sight = RemoteScreenSight { [weak self] in
        guard let self, access.obstacle == nil else { return nil }
        return access.link?.bytes.open(.screen, $0)
    }
    var onNotice: ((String) -> Void)?
    /// Touch ID was asked for and not given.
    var onNotUnlocked: (() -> Void)?
    /// Its displays, which one shows, or what this Mac may do there are others.
    var onDisplays: (() -> Void)?
    /// The person here wants to use it, not only to see it, where they may.
    private(set) var wantsControl = true

    private let middle = MachineObstacleView(id: "aere.screen")
    private let scroll = NSScrollView()
    private let picture = ScreenPictureView()
    private var isUnlocking = false, isAsking = false
    /// It asks for a yes there by itself once, when the person opened it.
    private var asksByItself = false
    /// False: another page is in its place.
    private(set) var isActive = false
    /// Its window can't be seen: nothing is on its way meanwhile.
    private var isCovered = false
    private var covering: DispatchWorkItem?, windowObserver: NSObjectProtocol?
    private var observers: [NSObjectProtocol] = []

    init(_ machine: UUID) {
        self.machine = machine
        access = MachineAccess(machine, .look)
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.screen.panel", label: "Screen")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        scroll.drawsBackground = false
        scroll.contentView = ScreenClipView()
        scroll.contentView.drawsBackground = false
        scroll.documentView = picture
        scroll.allowsMagnification = true
        scroll.minMagnification = 1
        scroll.maxMagnification = 5
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = Self.corner
        scroll.layer?.cornerCurve = .continuous
        scroll.layer?.masksToBounds = true
        middle.onPress = { [weak self] in self?.middlePressed() }
        [scroll, middle].forEach(addSubview)
        let canvas = picture.canvas
        picture.onKeyboard = { [weak self] in self?.needsDisplay = true }
        picture.onHand = { [weak self] in self?.sight.does($0) }
        sight.onPicture = { [weak canvas] in canvas?.show($0) }
        sight.onCopied = { [weak self] in self?.picture.copied($0) }
        sight.onChange = { [weak self] in self?.follow() }
        canvas.onBroken = { [weak self] in self?.sight.again() }
        canvas.onSize = { [weak self] _ in self?.needsLayout = true }
        observers = [NotificationCenter.default.addObserver(forName: RemoteMachines.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }, NotificationCenter.default.addObserver(forName: NSScrollView.didEndLiveMagnifyNotification, object: scroll, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.fit() }
        }]
        refresh()
    }

    isolated deinit { (observers + [windowObserver].compactMap { $0 }).forEach(NotificationCenter.default.removeObserver) }

    /// Away in the Dock, hidden, in another Space or behind others.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let windowObserver { NotificationCenter.default.removeObserver(windowObserver) }
        windowObserver = window.map { NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: $0, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.followWindow() }
        } }
    }

    private func followWindow() {
        covering?.cancel()
        covering = nil
        guard window?.occlusionState.contains(.visible) == false else {
            guard isCovered else { return }
            isCovered = false
            return refresh()
        }
        // (Not for a moment behind another window.)
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated {
            self?.isCovered = true
            self?.refresh()
        } }
        covering = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Coming and going

    /// The person wants it. Asks for what is needed before.
    func comeUp() {
        (isActive, asksByItself) = (true, true)
        sight.isWanted()
        refresh()
        if case .locked = access.obstacle { unlock() }
    }

    /// Its page is there again, without having been asked for: what is needed waits for a press.
    func comeBack() {
        isActive = true
        refresh()
    }

    /// Another page of that Mac is in front: nothing is on its way meanwhile, and it needs no Touch ID to come back.
    func rest() {
        isActive = false
        asksByItself = false
        isAsking = false
        sight.leave()
        picture.canvas.clear()
        scroll.magnification = 1
    }

    /// That Mac's page is away: Touch ID is asked for again.
    func leave() {
        rest()
        access.lock()
        refresh()
    }

    func refresh() {
        let obstacle = access.obstacle
        if case .asks(_, true, _) = obstacle { isAsking = false }
        if isActive {
            if case .asks(_, false, false) = obstacle, asksByItself { ask() }
            // From now on only the person asks again.
            if case .asks(_, _, true) = obstacle { asksByItself = false }
            if obstacle == nil { asksByItself = false }
            if obstacle == nil, !isCovered {
                sight.look(room: room)
            } else if sight.state != .off {
                sight.leave()
            }
        }
        follow()
    }

    /// What shows: the picture, or why there is none.
    private func follow() {
        let obstacle = access.obstacle, name = RemoteMachines.shared.machine(machine)?.name ?? "that Mac"
        let isLive = obstacle == nil && sight.state == .live
        middle.show(isLive ? ("", nil, false) : obstacle?.says(isUnlocking: isUnlocking, isAsking: isAsking) ?? sight.says(name))
        // While the line comes back what was seen stays, dimmed. Nothing else in the way leaves it there.
        var comesBack = obstacle == nil && (sight.state == .coming || sight.state == .off)
        if case .connecting = obstacle { comesBack = true }
        let shows = isLive || (comesBack && picture.canvas.size != nil)
        if !isLive, !comesBack { picture.canvas.clear() }
        picture.isInUse = isLive && wantsControl && sight.control == .on
        if scroll.isHidden == shows {
            scroll.isHidden = !shows
            needsDisplay = true
            if shows { InkSettleFade.comeIn(scroll) }
        } else if scroll.alphaValue != (isLive ? 1 : 0.45) {
            scroll.animator().alphaValue = isLive ? 1 : 0.45
        }
        onDisplays?()
    }

    private func unlock() {
        guard !isUnlocking else { return }
        isUnlocking = true
        follow()
        Task { @MainActor [weak self, access] in
            let isOpen = await access.unlock()
            guard let self else { return access.lock() }
            isUnlocking = false
            guard window != nil, isActive else { return leave() }
            refresh()
            if !isOpen { onNotUnlocked?() }
        }
    }

    private func ask() {
        guard !isAsking else { return }
        asksByItself = false
        isAsking = true
        follow()
        access.ask { [weak self] problem in
            guard let self else { return }
            isAsking = false
            if let problem { onNotice?(problem) }
            follow()
        }
    }

    private func middlePressed() {
        switch access.obstacle {
        case .locked: unlock()
        case .asks: ask()
        case nil: sight.tryAgain()
        default: break
        }
    }

    // MARK: Its pointer and keys

    var isInUse: Bool { picture.isInUse }

    /// On and off here; where that Mac hasn't allowed it yet, it is asked.
    func toggleControl() {
        let name = RemoteMachines.shared.machine(machine)?.name ?? "that Mac"
        switch sight.control {
        case .on:
            wantsControl.toggle()
            follow()
        case .notAllowedThere: onNotice?("macOS doesn\u{2019}t let Aere press for you there yet. Allow it on \(name), in System Settings, Privacy & Security, Accessibility.")
        case .off:
            wantsControl = true
            access.ask(.control) { [weak self] problem in self?.onNotice?(problem ?? "Allow it on \(name).") }
        }
    }

    // MARK: Closer

    /// As large as fits, or twice that.
    func toggleZoom() {
        guard sight.state == .live else { return }
        let isClose = scroll.magnification > 1.01, seen = scroll.documentVisibleRect
        let end = { [weak self] in MainActor.assumeIsolated { self?.fit() } }
        guard !AereTheme.reduceMotion else {
            scroll.setMagnification(isClose ? 1 : 2, centeredAt: NSPoint(x: seen.midX, y: seen.midY))
            return fit()
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            scroll.animator().setMagnification(isClose ? 1 : 2, centeredAt: NSPoint(x: seen.midX, y: seen.midY))
        }, completionHandler: { end() })
    }

    /// The pixels there are for all of it, also for what is out of sight now.
    private var room: RemoteScreenSize {
        let size = convertToBacking(NSRect(origin: .zero, size: bounds.insetBy(dx: Self.edge, dy: Self.edge).size)).size, times = scroll.magnification
        guard size.width >= 40, size.height >= 40 else { return .init(0, 0) }
        return RemoteScreenSize(Int(size.width * times), Int(size.height * times)).bounded
    }

    private func fit() { if sight.state != .off { sight.fit(room) } }

    // MARK: Layout

    private static let edge: CGFloat = 18, corner: CGFloat = 12
    /// As large as fits, in the picture's own shape.
    private var place: NSRect {
        let room = bounds.insetBy(dx: Self.edge, dy: Self.edge), shape = picture.canvas.size ?? RemoteScreenSize(16, 10)
        let scale = max(0, min(room.width / CGFloat(shape.width), room.height / CGFloat(shape.height)))
        let size = NSSize(width: (CGFloat(shape.width) * scale).rounded(), height: (CGFloat(shape.height) * scale).rounded())
        return NSRect(x: (room.midX - size.width / 2).rounded(), y: (room.midY - size.height / 2).rounded(), width: size.width, height: size.height)
    }

    override func layout() {
        super.layout()
        middle.frame = bounds
        let place = place
        if scroll.frame != place {
            scroll.frame = place
            picture.frame = NSRect(origin: .zero, size: place.size)
            needsDisplay = true
        }
        guard isActive, !isCovered, access.obstacle == nil else { return }
        if sight.state == .off { sight.look(room: room) } else if !inLiveResize { fit() }
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        fit()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        fit()
    }

    override func draw(_ dirtyRect: NSRect) {
        // The pen's line round the picture; red while the keyboard is that Mac's.
        guard !scroll.isHidden, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.addPath(ScribblePen.roughRoundedRect(scroll.frame.insetBy(dx: -2, dy: -2), radius: Self.corner + 2, seed: AereTheme.seed(for: "aere.screen.panel"), wobble: 0.5, outline: true).cgPath)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.setStrokeColor((picture.hasKeyboard ? AereTheme.Swatch.accent : .ink).cgColor(dark: dark))
        ctx.setLineWidth(2)
        ctx.drawPath(using: .fillStroke)
    }
}

/// (An `NSScrollView` that magnifies needs its clip view flipped as its content is.)
private final class ScreenClipView: NSClipView {
    override var isFlipped: Bool { true }
}
