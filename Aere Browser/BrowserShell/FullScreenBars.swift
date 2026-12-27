//
//  FullScreenBars.swift
//  Aere Browser
//
//  (Tabs on top, docs/features/tabs-on-top.md) In full screen the pointer at the screen's top edge brings the menu bar and, under
//  it, the window's empty title bar. macOS draws both over the window, 62 pt of it, and takes the clicks there: that is where the
//  address and the tabs are. So the window's content goes down with them and comes up again when they go.
//  Measured on macOS 27.3 (2026-12-26): nothing says how far they are, so their place is read while they can be moving.
//  Once the pointer is on the tabs it stays down as long as it is there: nothing slips away under a click.
//  With the tabs at the side nothing here runs: only the window's own buttons are up there.
//

import AppKit

@MainActor
final class FullScreenBars: NSResponder {
    private weak var root: BrowserRootView?
    private var link: CADisplayLink?
    private var areas: [NSTrackingArea] = []
    /// A menu is open: what it belongs to stays where it is.
    private var hasMenu = false
    /// When they were last out, or the pointer at the edge.
    private var lastSeen: CFTimeInterval = 0
    private var lastReach: CGFloat = 0
    /// What shows above the content while it is down and the bars have gone again: the Space's colour goes on.
    private lazy var gap = GapView(root: root)
    /// How far the content is down.
    private(set) var room: CGFloat = 0
    /// They are out, or may be coming.
    var isWatching: Bool { link != nil }

    /// They come from the edge itself.
    private static let edge: CGFloat = 6
    /// Points a second, on the way up.
    private static let speed: CGFloat = 480
    /// They start a moment after the pointer has reached it.
    private static let patience: TimeInterval = 0.8

    init(root: BrowserRootView) {
        self.root = root
        super.init()
        // The keyboard brings the menu bar too (⌃F2).
        NotificationCenter.default.addObserver(self, selector: #selector(menuOpened(_:)), name: NSMenu.didBeginTrackingNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(menuClosed(_:)), name: NSMenu.didEndTrackingNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var isNeeded: Bool { root?.tabsOnTop == true && root?.window?.styleMask.contains(.fullScreen) == true }

    func updateTrackingArea() {
        guard let root else { return }
        areas.forEach(root.removeTrackingArea)
        areas = []
        guard root.tabsOnTop, !AereLaunchOptions.current.isXCTestHost else { return }
        // The edge, and everything: where the window begins below the camera, a quick pointer is past the edge at once.
        areas = [Self.edge, root.bounds.height].map {
            NSTrackingArea(rect: NSRect(x: 0, y: 0, width: root.bounds.width, height: $0),
                           options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        }
        areas.forEach(root.addTrackingArea)
    }

    override func mouseEntered(with event: NSEvent) { if event.trackingArea === areas.first { watch() } }
    override func mouseExited(with event: NSEvent) {
        guard let root, let window = root.window else { return }
        if root.convert(window.mouseLocationOutsideOfEventStream, from: nil).y < Self.edge { watch() }
    }

    @objc private func menuOpened(_ note: Notification) {
        hasMenu = true
        guard let menu = note.object as? NSMenu, menu === NSApp.mainMenu, root?.window?.isMainWindow == true else { return }
        watch()
    }

    @objc private func menuClosed(_ note: Notification) { hasMenu = false }

    private func watch() {
        guard isNeeded, let root else { return }
        lastSeen = CACurrentMediaTime()
        guard link == nil else { return }
        let link = root.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard isNeeded else { return stop() }
        let now = CACurrentMediaTime()
        let reach = reach
        if reach >= room {
            // They slide in fast, and what is set now shows a frame later: a little ahead of them.
            give(min(max(reach, limit), reach + max(0, reach - lastReach) * 1.5))
        } else if !isInUse {
            // Up again with them, or by itself if they have gone before.
            give(AereTheme.reduceMotion ? reach : max(reach, room - CGFloat(link.targetTimestamp - link.timestamp) * Self.speed))
        } else {
            give(room)
        }
        lastReach = reach
        // Only the pointer's place is of interest while nothing moves.
        let rests = room > 0 && reach == 0 && isInUse
        link.preferredFrameRateRange = rests ? CAFrameRateRange(minimum: 8, maximum: 30, preferred: 15) : .default
        if room > 0 { lastSeen = now }
        if now - lastSeen > Self.patience { stop() }
    }

    /// The pointer is on the tabs or above them, or a card of theirs is open.
    private var isInUse: Bool {
        guard let root, let window = root.window else { return false }
        if hasMenu || root.sidebar.press != nil || root.sidebar.dragState != nil { return true }
        // (A drawer or a sheet needs the whole height.)
        if let overlay = root.overlay, case .anchored = overlay.placement { return true }
        let point = root.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let foot = root.floatsSidebar ? root.isSidebarRevealed ? root.floatingSidebarFrame.maxY : 0 : root.sidebar.frame.maxY
        return point.x >= 0 && point.x <= root.bounds.width && point.y >= -room && point.y <= foot + 6
    }

    /// As far as they come: the menu bar and the title bar under it.
    private var limit: CGFloat {
        guard let window = root?.window else { return 0 }
        let below = window.screen.map { max(0, $0.frame.maxY - window.frame.maxY) } ?? 0
        return max(0, (NSApp.mainMenu?.menuBarHeight ?? 0) - below) + (window.standardWindowButton(.closeButton)?.superview?.bounds.height ?? 0)
    }

    /// How far over the window the title bar's lower edge is. In full screen it stands in a window of its own, which macOS slides in.
    private var reach: CGFloat {
        guard let window = root?.window, let bar = window.standardWindowButton(.closeButton)?.superview, let home = bar.window, home !== window else { return 0 }
        let lower = home.convertToScreen(bar.convert(bar.bounds, to: nil)).minY
        return min(120, max(0, window.frame.maxY - lower)).rounded()
    }

    private func give(_ room: CGFloat) {
        let room = room.rounded()
        self.room = room
        gap.show(room > 0)
        // (The window's coordinates go upwards.) Nothing is laid out anew: the page goes down as it is.
        guard let root, root.frame.origin.y != -room else { return }
        root.setFrameOrigin(NSPoint(x: root.frame.origin.x, y: -room))
    }

    /// The Space's colour changed.
    func colorChanged() { if room > 0 { gap.needsDisplay = true } }

    /// Everything stands where it does without them.
    func stop() {
        guard link != nil || room > 0 else { return }
        link?.invalidate()
        link = nil
        lastReach = 0
        give(0)
        // Hidden tabs that came with them go, if the pointer is elsewhere by now.
        if let root, let window = root.window { root.floating.pointerMoved(to: root.convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
    }
}

/// Above the content's top edge, outside its bounds.
private final class GapView: NSView {
    private weak var root: BrowserRootView?
    private static let height: CGFloat = 120

    init(root: BrowserRootView?) {
        self.root = root
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ isShown: Bool) {
        guard isShown != (superview != nil), let root else { return }
        guard isShown else { return removeFromSuperview() }
        frame = NSRect(x: 0, y: -Self.height, width: root.bounds.width, height: Self.height)
        autoresizingMask = [.width]
        root.addSubview(self)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let root, let ctx = NSGraphicsContext.current?.cgContext else { return }
        root.paintBackdrop(ctx, rect: bounds, canvas: NSRect(origin: .zero, size: root.bounds.size))
    }
}
