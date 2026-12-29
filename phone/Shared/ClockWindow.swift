//
//  ClockWindow.swift
//  Aere Browser and Aere Agents (iPhone)
//
//  A page runs on behind the clock, and a light page on a dark phone needs a dark clock. iOS asks the topmost window how to
//  draw it, and SwiftUI's own always answers "as the phone is". So this one lies over it, empty, only while the page is the other way round.
//

import Foundation
import SwiftUI
import UIKit

/// The clock in dark or light letters, whatever the phone is. Nil: as iOS has it.
struct ClockInk: UIViewRepresentable {
    let style: UIStatusBarStyle?
    var isHidden = false
    /// This app has its buttons in iOS's strip at the side of a Duo.
    var hasStrip = false

    func makeUIView(context: Context) -> ClockHolder { ClockHolder() }
    func updateUIView(_ holder: ClockHolder, context: Context) {
        holder.hasStrip = hasStrip
        holder.isAway = isHidden
        holder.style = style
    }
    static func dismantleUIView(_ holder: ClockHolder, coordinator: ()) { holder.style = nil }
}

final class ClockHolder: UIView {
    var style: UIStatusBarStyle? { didSet { if style != oldValue { apply() } } }
    /// (Asked of the topmost window too.)
    var isAway = false { didSet { if isAway != oldValue { apply() } } }
    var hasStrip = false
    private var cover: UIWindow?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        apply()
    }

    private func apply() {
        guard let style, let scene = window?.windowScene else {
            cover?.isHidden = true
            cover = nil
            return
        }
        let cover = self.cover ?? UIWindow(windowScene: scene)
        self.cover = cover
        let asked = cover.rootViewController as? ClockAnswer ?? ClockAnswer()
        asked.hasStrip = hasStrip
        asked.style = style
        asked.isAway = isAway
        cover.rootViewController = asked
        cover.windowLevel = .normal + 1
        cover.backgroundColor = .clear
        cover.isUserInteractionEnabled = false
        cover.accessibilityElementsHidden = true
        cover.isHidden = false
        UIView.animate(withDuration: 0.2) { asked.setNeedsStatusBarAppearanceUpdate() }
    }
}

private final class ClockAnswer: UIViewController {
    var style = UIStatusBarStyle.default
    var isAway = false
    var hasStrip = false
    override var preferredStatusBarStyle: UIStatusBarStyle { style }
    override var prefersStatusBarHidden: Bool { isAway || super.prefersStatusBarHidden }
    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }
    /// As the app's own screens have it (`withoutStrip`). Without it a Duo sets the clock as beside a strip of buttons: over the battery, on the page.
    @available(iOS 27.1, *)
    override var preferredVerticalBarBehavior: UIVerticalBarBehavior { hasStrip ? super.preferredVerticalBarBehavior : .disabled }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
}
