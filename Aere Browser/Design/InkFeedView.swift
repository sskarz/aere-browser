//
//  InkFeedView.swift
//  Aere Browser
//
//  The ink trail (`InkFeedLayer`) in a view that starts and stops it by itself.
//

import AppKit
import QuartzCore

/// An ink trail in a view of its own: it runs only while it can be seen, and never under Reduce Motion.
///
/// Core Animation drops a layer's animations when its view leaves the window, so whoever starts a feed once finds it
/// standing still when the view comes back (a project's page after a look at a tab). This view starts it again. Out of its
/// window, hidden (itself or what it is in), or in a window that is covered, minimised or on another desktop, nothing runs;
/// thanks to the shared clock it goes on where it would have been.
class InkFeedView: FlippedView {
    private let feed = InkFeedLayer()
    private var look: (geometry: InkFeedLayer.Geometry, ink: AereTheme.Swatch, pen: AereTheme.Swatch?)?
    /// (Tests.)
    var isAnimating: Bool { feed.isAnimating }

    init(frame: NSRect = .zero, showsPen: Bool = true) {
        super.init(frame: frame)
        wantsLayer = true
        feed.showsPen = showsPen
        layer?.addSublayer(feed)
        setAccessibilityElement(false)
        // (Reduce Motion, in Aere's settings and the Mac's.)
        NotificationCenter.default.addObserver(self, selector: #selector(updateAnimation), name: AereSettings.didChangeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updateAnimation),
                                                          name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Lays the trail out over the whole view.
    func show(_ geometry: InkFeedLayer.Geometry, ink: AereTheme.Swatch, pen: AereTheme.Swatch? = nil) {
        look = (geometry, ink, pen)
        applyLook()
        updateAnimation()
    }

    private func applyLook() {
        guard let look else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        feed.frame = bounds
        feed.configure(geometry: look.geometry, ink: look.ink.cgColor(dark: dark), penColor: look.pen?.cgColor(dark: dark))
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default, covered = NSWindow.didChangeOcclusionStateNotification
        center.removeObserver(self, name: covered, object: nil)
        if let window { center.addObserver(self, selector: #selector(updateAnimation), name: covered, object: window) }
        updateAnimation()
    }

    override func viewDidHide() { super.viewDidHide(); updateAnimation() }
    override func viewDidUnhide() { super.viewDidUnhide(); updateAnimation() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLook()
    }

    @objc private func updateAnimation() {
        // (Test windows never come on screen.)
        let isSeen = window.map { $0.occlusionState.contains(.visible) || AereLaunchOptions.current.isXCTestHost } ?? false
        if isSeen, !isHiddenOrHasHiddenAncestor, !AereTheme.reduceMotion { feed.start() } else { feed.stop() }
    }
}
