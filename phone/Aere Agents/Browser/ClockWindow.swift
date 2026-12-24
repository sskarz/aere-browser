//
//  ClockWindow.swift
//  Aere Agents
//
//  (iPhone browser) A page runs on behind the clock, and a light page on a dark phone needs a dark clock. iOS asks the topmost window how to
//  draw it, and SwiftUI's own always answers "as the phone is". So this one lies over it, empty, only while the page is the other way round.
//

import Foundation
import SwiftUI
import UIKit

/// The clock in dark or light letters, whatever the phone is. Nil: as iOS has it.
struct ClockInk: UIViewRepresentable {
    let style: UIStatusBarStyle?

    func makeUIView(context: Context) -> ClockHolder { ClockHolder() }
    func updateUIView(_ holder: ClockHolder, context: Context) { holder.style = style }
    static func dismantleUIView(_ holder: ClockHolder, coordinator: ()) { holder.style = nil }
}

final class ClockHolder: UIView {
    var style: UIStatusBarStyle? { didSet { if style != oldValue { apply() } } }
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
        asked.style = style
        cover.rootViewController = asked
        cover.windowLevel = .normal + 1
        cover.backgroundColor = .clear
        cover.isUserInteractionEnabled = false
        cover.accessibilityElementsHidden = true
        cover.isHidden = false
        asked.setNeedsStatusBarAppearanceUpdate()
    }
}

private final class ClockAnswer: UIViewController {
    var style = UIStatusBarStyle.default
    override var preferredStatusBarStyle: UIStatusBarStyle { style }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
    /// As the app's own screens have it (Panes.swift). Without it a Duo sets the clock as beside a strip of buttons: over the battery, on the page.
    @available(iOS 27.1, *)
    override var preferredVerticalBarBehavior: UIVerticalBarBehavior { .disabled }
}
