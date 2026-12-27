//
//  KeyboardFinger.swift
//  Aere Browser and Aere Agents (iPhone)
//
//  How a finger puts the keyboard away on a page that scrolls: a tap beside what is written in, or a short pull down. iOS's own way has the
//  finger go all the way down to the keyboard, and take it from there.
//

import Foundation
import SwiftUI
import UIKit

extension View {
    /// On what is in a scroll view. A tap still does what it does besides: links, buttons and a finger that rests work as without a keyboard.
    /// `byTap`: not where the person goes on writing after a press. Then a pull does it only where the list begins, not on the way back up there.
    func putsKeyboardAway(byTap: Bool = true) -> some View { modifier(PutsKeyboardAway(byTap: byTap)) }
}

private struct PutsKeyboardAway: ViewModifier {
    let byTap: Bool
    @State private var finger = KeyboardFinger()
    func body(content: Content) -> some View { content.background { ScrollFinder { finger.watch($0, byTap: byTap) } } }
}

final class KeyboardFinger: NSObject, UIGestureRecognizerDelegate {
    /// When the paper around a field was pressed last: that is for writing on, and iOS knows only how large the words are.
    static var wrote = Date.distantPast

    private lazy var tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
    private lazy var pull = UIPanGestureRecognizer(target: self, action: #selector(pulled))
    private var byTap = true
    /// The one that is written in.
    private weak var field: UIView?

    func watch(_ scroll: UIScrollView, byTap: Bool) {
        self.byTap = byTap
        // (Not the scroll view's own: that one doesn't begin on a page that has room for everything.)
        let all: [UIGestureRecognizer] = byTap ? [tap, pull] : [pull]
        for one in all where one.view !== scroll {
            one.delegate = self
            one.cancelsTouchesInView = false
            scroll.addGestureRecognizer(one)
        }
        pull.maximumNumberOfTouches = 1
    }

    @objc private func tapped() {
        // A moment later: what was pressed may bring another page, which has to be there before the keyboard goes (`pagesChanged` in Aere Agents), or
        // another field, which has the keyboard by then. The old one has nothing to give away any more.
        Task { [weak field] in
            try? await Task.sleep(for: .milliseconds(60))
            if Self.wrote.timeIntervalSinceNow < -0.3 { field?.resignFirstResponder() }
        }
    }

    @objc private func pulled() {
        if pull.state == .changed, pull.translation(in: pull.view?.window).y > 24 { field?.resignFirstResponder() }
    }

    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        var start = recognizer.location(in: nil)
        if recognizer === pull {
            let way = pull.translation(in: pull.view?.window), speed = pull.velocity(in: pull.view?.window)
            // (Not `== .zero`: on an open iPhone Duo it is off by a hair, either way.)
            let by = hypot(way.x, way.y) < 1 ? speed : way
            guard by.y > abs(by.x) else { return false }
            if !byTap, let list = pull.view as? UIScrollView, list.contentOffset.y > 1 - list.adjustedContentInset.top { return false }
            // It has come some way by now.
            start.x -= way.x
            start.y -= way.y
        }
        field = (recognizer.view?.window).flatMap { Self.written(in: $0) }
        // In the field the finger moves the cursor, or what is written.
        return field.map { !$0.convert($0.bounds, to: nil).insetBy(dx: -12, dy: -12).contains(start) } ?? false
    }

    /// With whatever else the finger does there. Not once it rested on something: the page would move away from under the card that comes.
    /// And a finger that moves the page doesn't tap: iOS takes up to 45 points for a tap still.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        if other is UILongPressGestureRecognizer || other === tap { return false }
        return recognizer !== tap || !(other is UIPanGestureRecognizer)
    }

    private static func written(in view: UIView) -> UIView? {
        if view.isFirstResponder { return view is UITextField || (view as? UITextView)?.isEditable == true ? view : nil }
        for one in view.subviews { if let found = written(in: one) { return found } }
        return nil
    }
}

/// Tells which scroll view it stands in.
struct ScrollFinder: UIViewRepresentable {
    let found: (UIScrollView) -> Void

    func makeUIView(context: Context) -> Finder {
        let view = Finder()
        view.found = found
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Finder, context: Context) {}

    final class Finder: UIView {
        var found: ((UIScrollView) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // (Not as it leaves: the page made anew has said its own by then.)
            guard window != nil else { return }
            var above = superview
            while let view = above, !(view is UIScrollView) { above = view.superview }
            if let scroll = above as? UIScrollView { found?(scroll) }
        }
    }
}
