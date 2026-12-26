//
//  FullScreenBars.swift
//  Aere Browser
//
//  (Tabs on top, docs/features/tabs-on-top.md) In full screen the pointer at the screen's top edge brings the menu bar and, under
//  it, the window's empty title bar. macOS draws both over the window, 62 pt of it, and takes the clicks there: that is where the
//  address and the tabs are. So the window's content goes down with them and comes up again when they go.
//  Measured on macOS 27.3 (2026-12-26): nothing says how far they are, so their place is read while they can be moving.
//  With the tabs at the side nothing here runs: only the window's own buttons are up there.
//

import AppKit

@MainActor
final class FullScreenBars: NSResponder {
    private weak var root: BrowserRootView?
    private var link: CADisplayLink?
    private var area: NSTrackingArea?
    /// When they were last out, or the pointer at the edge.
    private var lastSeen: CFTimeInterval = 0
    /// How far down they are over the window.
    private(set) var room: CGFloat = 0
    /// They are out, or may be coming.
    var isWatching: Bool { link != nil }

    /// They come from the edge itself.
    private static let edge: CGFloat = 6
    /// They start a moment after the pointer has reached it.
    private static let patience: TimeInterval = 0.8

    init(root: BrowserRootView) {
        self.root = root
        super.init()
        // The keyboard brings the menu bar too (⌃F2).
        NotificationCenter.default.addObserver(self, selector: #selector(menuOpened(_:)), name: NSMenu.didBeginTrackingNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var isNeeded: Bool { root?.tabsOnTop == true && root?.window?.styleMask.contains(.fullScreen) == true }

    func updateTrackingArea() {
        guard let root else { return }
        area.map(root.removeTrackingArea)
        area = nil
        guard root.tabsOnTop, !AereLaunchOptions.current.isXCTestHost else { return }
        let area = NSTrackingArea(rect: NSRect(x: 0, y: 0, width: root.bounds.width, height: Self.edge),
                                  options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        root.addTrackingArea(area)
        self.area = area
    }

    override func mouseEntered(with event: NSEvent) { watch() }
    override func mouseExited(with event: NSEvent) {}

    @objc private func menuOpened(_ note: Notification) {
        guard let menu = note.object as? NSMenu, menu === NSApp.mainMenu, root?.window?.isMainWindow == true else { return }
        watch()
    }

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
        give(reach)
        if room > 0 { lastSeen = now }
        if now - lastSeen > Self.patience { stop() }
    }

    /// How far over the window the title bar's lower edge is. In full screen it stands in a window of its own, which macOS slides in.
    private var reach: CGFloat {
        guard let window = root?.window, let bar = window.standardWindowButton(.closeButton)?.superview, let home = bar.window, home !== window else { return 0 }
        let lower = home.convertToScreen(bar.convert(bar.bounds, to: nil)).minY
        return min(120, max(0, window.frame.maxY - lower)).rounded()
    }

    private func give(_ room: CGFloat) {
        self.room = room
        // (The window's coordinates go upwards.) Nothing is laid out anew: the page goes down as it is.
        guard let root, root.frame.origin.y != -room else { return }
        root.setFrameOrigin(NSPoint(x: root.frame.origin.x, y: -room))
    }

    /// Everything stands where it does without them.
    func stop() {
        guard link != nil || room > 0 else { return }
        link?.invalidate()
        link = nil
        give(0)
        // Hidden tabs that came with them go, if the pointer is elsewhere by now.
        if let root, let window = root.window { root.floating.pointerMoved(to: root.convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
    }
}
