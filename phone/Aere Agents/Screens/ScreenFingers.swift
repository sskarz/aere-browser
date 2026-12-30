//
//  ScreenFingers.swift
//  Aere Agents
//
//  (Screen and terminal, 2026-12-29) Fingers and keys on a Mac's screen, as iOS sees them. What they mean there is `PhoneFingers`'. The picture
//  works like an iPhone (a tap is a click where it was, a drag scrolls, hold and drag drags), the pad under it like a Mac's trackpad.
//

import AereAgentKit
import AerePhoneKit
import GameController
import SwiftUI
import UIKit

@MainActor
final class ScreenTouch: NSObject, UIGestureRecognizerDelegate {
    private let screen: PhoneScreen
    private let isPad: Bool
    private var fingers: PhoneFingers { screen.fingers }
    /// (The picture) Where on the display that is, or nil.
    var place: (CGPoint) -> RemotePoint? = { _ in nil }
    /// (The picture) How wide the display is here now.
    var width: () -> CGFloat = { 0 }
    /// (The pad) The pointer is there now.
    var onPointer: ((RemotePoint) -> Void)?
    /// The person works here.
    var onTouch: (() -> Void)?
    var isOn = false { didSet { follow() } }
    /// (The picture) One finger scrolls there. Not while it moves the picture.
    var scrolls = true { didSet { follow() } }

    private weak var view: UIView?
    private let tap = UITapGestureRecognizer(), tapOfTwo = UITapGestureRecognizer(), hold = UILongPressGestureRecognizer(), pan = UIPanGestureRecognizer(), panOfTwo = UIPanGestureRecognizer()
    /// Where the last finger came down.
    private var landed = CGPoint.zero
    private var start: RemotePoint?, last = CGPoint.zero, lastAt = 0.0, isDragging = false
    private let roll = ScreenRoll()
    private var stoppedAt = 0.0

    init(_ screen: PhoneScreen, isPad: Bool) {
        self.screen = screen
        self.isPad = isPad
        super.init()
        roll.onMove = { [weak self] in self?.scroll($0, $1) }
    }

    func stand(on view: UIView) {
        self.view = view
        tap.addTarget(self, action: #selector(tapped))
        tapOfTwo.addTarget(self, action: #selector(tappedWithTwo))
        tapOfTwo.numberOfTouchesRequired = 2
        hold.addTarget(self, action: #selector(held))
        hold.minimumPressDuration = 0.33
        pan.addTarget(self, action: #selector(panned))
        pan.maximumNumberOfTouches = 1
        panOfTwo.addTarget(self, action: #selector(pannedWithTwo))
        panOfTwo.minimumNumberOfTouches = 2
        panOfTwo.maximumNumberOfTouches = 2
        for one in [tap, tapOfTwo, hold, pan] + (isPad ? [panOfTwo] : []) {
            one.delegate = self
            view.addGestureRecognizer(one)
        }
        follow()
    }

    private func follow() {
        [tap, tapOfTwo, hold, panOfTwo].forEach { $0.isEnabled = isOn }
        pan.isEnabled = isOn && (isPad || scrolls)
        if !isOn { roll.stop() }
    }

    /// The phone is folded or turned under a finger, or the page goes: what it held is let go.
    func leave() {
        roll.stop()
        if start != nil { fingers.drop() }
        start = nil
        // (UIKit cancels what goes on in one that is turned off.)
        [tap, tapOfTwo, hold, pan, panOfTwo].forEach { $0.isEnabled = false }
        follow()
    }

    // MARK: UIKit asks

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // A finger stops what rolls, and does nothing else by that.
        if roll.isOn {
            roll.stop()
            stoppedAt = CACurrentMediaTime()
        }
        landed = touch.location(in: view)
        return true
    }

    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool { isPad || recognizer === panOfTwo || place(recognizer.location(in: view)) != nil }

    /// The page goes back from the edge of the screen, not in the middle of a drag.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        recognizer === pan && other is UIPanGestureRecognizer && !(other is UIScreenEdgePanGestureRecognizer) && other.view !== view
    }

    // MARK: What they do

    @objc private func tapped() {
        onTouch?()
        guard CACurrentMediaTime() - stoppedAt > 0.35 else { return }
        let finger = tap.location(in: view)
        ring(finger)
        if let place = isPad ? fingers.pointer : place(finger) { fingers.tap(place, finger: isPad ? .zero : finger) }
    }

    @objc private func tappedWithTwo() {
        onTouch?()
        let finger = tapOfTwo.location(in: view)
        ring(finger)
        if let place = isPad ? fingers.pointer : place(finger) { fingers.tapWithTwo(place) }
    }

    @objc private func held() {
        let finger = hold.location(in: view)
        switch hold.state {
        case .began:
            onTouch?()
            start = isPad ? fingers.pointer : place(finger)
            (last, isDragging) = (finger, false)
            lastAt = CACurrentMediaTime()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            ring(finger)
        case .changed:
            guard let start else { return }
            let by = CGPoint(x: finger.x - last.x, y: finger.y - last.y)
            // (A finger that only rests moves a little too.)
            guard isDragging || hypot(by.x, by.y) > 5 else { return }
            isDragging = true
            if isPad {
                let now = CACurrentMediaTime()
                fingers.push(x: by.x, y: by.y, speed: hypot(by.x, by.y) / max(now - lastAt, 0.008), on: screen.display, holds: true)
                lastAt = now
                onPointer?(fingers.pointer)
            } else if let place = place(finger) { fingers.drag(from: start, to: place) }
            last = finger
        case .ended:
            if let start { fingers.letGo(isPad ? fingers.pointer : start) }
            start = nil
        case .cancelled, .failed:
            fingers.drop()
            start = nil
        default: break
        }
    }

    @objc private func panned() {
        let by = pan.translation(in: view), speed = pan.velocity(in: view)
        pan.setTranslation(.zero, in: view)
        guard !isPad else {
            if pan.state == .began { onTouch?() }
            guard pan.state == .began || pan.state == .changed else { return }
            fingers.push(x: by.x, y: by.y, speed: hypot(speed.x, speed.y), on: screen.display)
            onPointer?(fingers.pointer)
            return
        }
        // What the finger came down on scrolls: by the time iOS calls it a drag, the finger is over something else.
        if pan.state == .began, let place = place(landed) ?? place(pan.location(in: view)) {
            onTouch?()
            fingers.scrolls(at: place)
        }
        scrolled(pan.state, by, speed)
    }

    @objc private func pannedWithTwo() {
        let by = panOfTwo.translation(in: view), speed = panOfTwo.velocity(in: view)
        panOfTwo.setTranslation(.zero, in: view)
        if panOfTwo.state == .began {
            onTouch?()
            fingers.scrolls(at: fingers.pointer)
        }
        scrolled(panOfTwo.state, by, speed)
    }

    private func scrolled(_ state: UIGestureRecognizer.State, _ by: CGPoint, _ speed: CGPoint) {
        switch state {
        case .began, .changed: scroll(by.x, by.y)
        case .ended:
            scroll(by.x, by.y)
            roll.start(speed)
        default: break
        }
    }

    /// What is under the finger stays under it.
    private func scroll(_ x: CGFloat, _ y: CGFloat) {
        let width = width(), times = isPad ? 2.4 : width > 0 ? CGFloat(screen.display.width) / width : 1
        fingers.scroll(x: x * times, y: y * times)
    }

    /// Where the finger was: the answer comes from far away.
    private func ring(_ finger: CGPoint) {
        guard let view else { return }
        let ring = CAShapeLayer(), side: CGFloat = 48
        ring.path = PenDrawing(data: "M42 11C28 4 9 12 8 31C7 50 24 54 38 50C52 46 54 30 49 18", box: CGSize(width: 60, height: 60)).path(in: CGRect(x: 0, y: 0, width: side, height: side)).cgPath
        ring.frame = CGRect(x: finger.x - side / 2, y: finger.y - side / 2, width: side, height: side)
        ring.fillColor = nil
        ring.strokeColor = UIColor(Color.signal).resolvedColor(with: view.traitCollection).cgColor
        ring.lineWidth = 3.2
        ring.lineCap = .round
        ring.zPosition = 10
        ring.opacity = 0
        view.layer.addSublayer(ring)
        CATransaction.begin()
        CATransaction.setCompletionBlock { ring.removeFromSuperlayer() }
        let fades = CABasicAnimation(keyPath: "opacity"), grows = CABasicAnimation(keyPath: "transform.scale"), both = CAAnimationGroup()
        (fades.fromValue, fades.toValue) = (1, 0)
        (grows.fromValue, grows.toValue) = (0.4, 1.15)
        both.animations = UIAccessibility.isReduceMotionEnabled ? [fades] : [fades, grows]
        both.duration = 0.42
        both.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ring.add(both, forKey: "ring")
        CATransaction.commit()
    }
}

/// What was scrolled rolls on, as everywhere on an iPhone.
@MainActor
private final class ScreenRoll: NSObject {
    var onMove: ((CGFloat, CGFloat) -> Void)?
    private var clock: CADisplayLink?, speed = CGPoint.zero, before = 0.0
    var isOn: Bool { clock != nil }

    func start(_ speed: CGPoint) {
        stop()
        guard hypot(speed.x, speed.y) > 120 else { return }
        self.speed = speed
        before = CACurrentMediaTime()
        // (It keeps this until it stops, which it does by itself.)
        clock = CADisplayLink(target: self, selector: #selector(step))
        clock?.add(to: .main, forMode: .common)
    }

    func stop() {
        clock?.invalidate()
        clock = nil
    }

    @objc private func step() {
        let now = CACurrentMediaTime(), passed = min(now - before, 0.1), slower = pow(0.998, passed * 1_000)
        before = now
        onMove?(speed.x * passed, speed.y * passed)
        speed = CGPoint(x: speed.x * slower, y: speed.y * slower)
        if hypot(speed.x, speed.y) < 18 { stop() }
    }
}

// MARK: - Keys

/// The phone's own keyboard, or a real one. Nothing of what is written is kept here: there is no text, only that Mac.
final class ScreenKeyboard: UIView, UIKeyInput {
    private let fingers: PhoneFingers
    private var isInUse = false, isWriting = false
    private var observers: [NSObjectProtocol] = []

    init(_ fingers: PhoneFingers) {
        self.fingers = fingers
        super.init(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        isAccessibilityElement = false
        inputAssistantItem.leadingBarButtonGroups = []
        inputAssistantItem.trailingBarButtonGroups = []
        // A real keyboard came or went.
        observers = [Notification.Name.GCKeyboardDidConnect, .GCKeyboardDidDisconnect].map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.followKeys() } }
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    private static var isReal: Bool { GCKeyboard.coalesced != nil }

    func follow(isInUse: Bool, isWriting: Bool, takesKeys: Bool) {
        let begins = isInUse && !self.isInUse, changes = isWriting != self.isWriting
        (self.isInUse, self.isWriting) = (isInUse, isWriting)
        // (Not in the middle of SwiftUI's own work.)
        if begins || changes || !isInUse { Task { [weak self] in self?.move(takesKeys && begins) } }
    }

    private func move(_ takesKeys: Bool) {
        guard isInUse else {
            if isFirstResponder { resignFirstResponder() }
            return
        }
        if isFirstResponder {
            if isWriting || Self.isReal { reloadInputViews() } else { resignFirstResponder() }
        } else if isWriting || (takesKeys && Self.isReal) { becomeFirstResponder() }
    }

    /// The person works here: a real keyboard writes here too.
    func take() { if isInUse, !isFirstResponder, Self.isReal { becomeFirstResponder() } }
    private func followKeys() { if isFirstResponder, !isWriting, !Self.isReal { resignFirstResponder() } }

    override var canBecomeFirstResponder: Bool { isInUse }
    /// Nothing comes up for a real keyboard alone.
    override var inputView: UIView? { isWriting ? nil : nothing }
    private let nothing = UIView()

    @discardableResult override func resignFirstResponder() -> Bool {
        let isOver = super.resignFirstResponder()
        if isOver {
            fingers.letGoOfAll()
            if fingers.isWriting { fingers.isWriting = false }
        }
        return isOver
    }

    // MARK: Written

    var hasText: Bool { true }
    func insertText(_ text: String) { fingers.type(text) }
    func deleteBackward() { fingers.press(.delete) }

    // It is written as it is: that Mac corrects by itself what it corrects.
    var autocorrectionType = UITextAutocorrectionType.no
    var autocapitalizationType = UITextAutocapitalizationType.none
    var spellCheckingType = UITextSpellCheckingType.no
    var smartQuotesType = UITextSmartQuotesType.no
    var smartDashesType = UITextSmartDashesType.no
    var smartInsertDeleteType = UITextSmartInsertDeleteType.no
    var inlinePredictionType = UITextInlinePredictionType.no

    // MARK: Pressed

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) { press(presses, isDown: true) { super.pressesBegan($0, with: event) } }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) { press(presses, isDown: false) { super.pressesEnded($0, with: event) } }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) { press(presses, isDown: false) { super.pressesCancelled($0, with: event) } }

    private func press(_ presses: Set<UIPress>, isDown: Bool, others: (Set<UIPress>) -> Void) {
        let rest = presses.filter { press in
            guard let key = press.key else { return true }
            return !fingers.key(key.keyCode.rawValue, isDown: isDown, hasCaps: key.modifierFlags.contains(.alphaShift))
        }
        if !rest.isEmpty { others(rest) }
    }
}
