//
//  InkTrail.swift
//  Aere Browser and Aere Agents (iPhone)
//
//  Something works: the Mac's ink trail (`InkFeedLayer`, "Paper Feed"). The pen stays at the right end and only goes up and down, what it wrote
//  slides away to the left and fades. Core Animation runs it, not the app: it stays smooth while an answer comes in and the page is laid out
//  with every word. For how far something has come there is `InkLine`.
//

import CoreGraphics
import Foundation
import QuartzCore
import SwiftUI
import UIKit

/// As large as its frame.
struct InkTrail: UIViewRepresentable {
    var color = Color.signal
    var line: CGFloat = 2.6
    /// The red pen at its end.
    var hasPen = false
    /// Something waits for the person: the ink rests where it is.
    var isStill = false

    func makeUIView(context: Context) -> InkTrailView { InkTrailView() }

    func updateUIView(_ view: InkTrailView, context: Context) {
        view.show(.init(ink: UIColor(color), line: line, hasPen: hasPen, isCalm: context.environment.accessibilityReduceMotion, isStill: isStill))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: InkTrailView, context: Context) -> CGSize? { proposal.replacingUnspecifiedDimensions(by: CGSize(width: 46, height: 14)) }
}

final class InkTrailView: UIView {
    struct Look: Equatable { var ink: UIColor, line: CGFloat, hasPen: Bool, isCalm: Bool, isStill: Bool }

    private let feed = InkFeedLayer()
    private var look: Look?

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.addSublayer(feed)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self, UITraitDisplayScale.self]) { (view: InkTrailView, _) in view.setNeedsLayout() }
        // iOS drops what Core Animation runs while the app is away.
        NotificationCenter.default.addObserver(self, selector: #selector(cameBack), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ new: Look) {
        guard new != look else { return }
        look = new
        feed.showsPen = new.hasPen
        setNeedsLayout()
        run()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let look, bounds.width > 0, bounds.height > 0 else { return }
        layer.contentsScale = max(1, traitCollection.displayScale)
        // (What runs was made for the old height.)
        if feed.bounds.size != bounds.size {
            rest(false)
            feed.stop()
        }
        feed.frame = bounds
        // The pen is 5 points wide. (A stroke goes up to 1.13 of the amplitude.)
        let half = max(look.line, look.hasPen ? 5 : 0) / 2, end = bounds.width - half
        feed.configure(geometry: .init(penX: end, midY: bounds.midY, amplitude: max(0, bounds.height / 2 - half) / 1.13, wavelength: 23, lineWidth: look.line, fadeLeft: bounds.width * 0.5, fadeRight: look.hasPen ? 0 : 7),
                       ink: look.ink.resolvedColor(with: traitCollection).cgColor, penColor: UIColor(Color.signal).resolvedColor(with: traitCollection).cgColor)
        run()
    }

    /// And as it leaves the window.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        run()
    }

    @objc private func cameBack() {
        rest(false)
        feed.stop()
        feed.removeAnimation(forKey: "calm")
        run()
    }

    /// (Every trail runs by one clock: it goes on where it would have been.)
    private func run() {
        let isStill = look?.isStill == true && window != nil
        if isStill, feed.speed == 0 { return }
        rest(false)
        if window != nil, look?.isCalm == false { feed.start() } else { feed.stop() }
        // With less motion it stays where it is and fades a little, on and on.
        if window == nil || isStill || look?.isCalm != true {
            feed.removeAnimation(forKey: "calm")
        } else if feed.animation(forKey: "calm") == nil {
            let fade = CABasicAnimation(keyPath: "opacity")
            (fade.fromValue, fade.toValue, fade.duration, fade.autoreverses, fade.repeatCount) = (1, 0.3, 1, true, .infinity)
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            feed.add(fade, forKey: "calm")
        }
        rest(isStill)
    }

    /// Its time stands still, and with it all that runs. (Only what was started before that: a start counts from the clock.)
    private func rest(_ isStill: Bool) {
        guard isStill != (feed.speed == 0) else { return }
        let now = feed.convertTime(CACurrentMediaTime(), from: nil)
        (feed.speed, feed.timeOffset) = isStill ? (0, now) : (1, 0)
    }
}
