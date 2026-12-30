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
        view.isMultipleTouchEnabled = true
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

/// The phone's own keyboard, or a real one. It writes in the little text of `PhoneTyping`, whose cursor always is at the end.
final class ScreenKeyboard: UIView, UITextInput {
    private let fingers: PhoneFingers
    private var isInUse = false, isWriting = false
    private var observers: [NSObjectProtocol] = []

    init(_ fingers: PhoneFingers) {
        self.fingers = fingers
        super.init(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        isAccessibilityElement = false
        // (Not while iOS is in the middle of changing it.)
        fingers.onForget = { [weak self] in
            self?.chosen = nil
            Task { self?.tellNew() }
        }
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
            (draft, chosen) = ("", nil)
            fingers.letGoOfAll()
            if fingers.isWriting { fingers.isWriting = false }
        }
        return isOver
    }

    // MARK: Written

    var hasText: Bool { true }
    /// Not a word yet (Pinyin): that Mac gets it when it is one.
    private var draft = ""
    /// What iOS is about to put something else in the place of.
    private var chosen: Range<Int>?
    private var all: String { fingers.typing.text + draft }
    private var end: Int { all.utf16.count }

    func insertText(_ text: String) {
        draft = ""
        write(text, in: chosen ?? fingers.typing.length..<fingers.typing.length)
    }
    func deleteBackward() {
        if !draft.isEmpty { draft.removeLast() } else { write("", in: chosen ?? fingers.typing.last) }
    }
    private func write(_ text: String, in range: Range<Int>) {
        chosen = nil
        fingers.write(text, in: range)
    }

    /// What iOS remembers of the text is gone.
    private func tellNew() {
        // (A draft goes on.)
        guard isFirstResponder, draft.isEmpty else { return }
        inputDelegate?.textWillChange(self)
        inputDelegate?.selectionWillChange(self)
        inputDelegate?.selectionDidChange(self)
        inputDelegate?.textDidChange(self)
    }

    /// Places in it are numbers, in UTF-16. `text`: in which one (`PhoneTyping.number`).
    private final class Place: UITextPosition {
        let at: Int, text: Int
        init(_ at: Int, _ text: Int) { (self.at, self.text) = (at, text) }
    }
    private final class Stretch: UITextRange {
        let range: Range<Int>, text: Int
        init(_ range: Range<Int>, _ text: Int) { (self.range, self.text) = (range, text) }
        override var start: UITextPosition { Place(range.lowerBound, text) }
        override var end: UITextPosition { Place(range.upperBound, text) }
        override var isEmpty: Bool { range.isEmpty }
    }
    private func place(_ at: Int) -> Place { Place(at, fingers.typing.number) }
    private func stretch(_ range: Range<Int>) -> Stretch { Stretch(range, fingers.typing.number) }
    private func isOld(_ stretch: UITextRange) -> Bool { (stretch.start as? Place)?.text != fingers.typing.number }
    private func number(_ place: UITextPosition) -> Int { (place as? Place)?.text ?? -1 }
    private func at(_ place: UITextPosition) -> Int { min((place as? Place)?.at ?? end, end) }
    private func range(_ stretch: UITextRange) -> Range<Int> {
        let start = at(stretch.start)
        return start..<max(start, at(stretch.end))
    }

    func text(in range: UITextRange) -> String? {
        let range = self.range(range)
        return (all as NSString).substring(with: NSRange(location: range.lowerBound, length: range.count))
    }
    func replace(_ range: UITextRange, withText text: String) {
        draft = ""
        // What it was meant for is somewhere else by now.
        guard !isOld(range) else { return }
        write(text, in: self.range(range))
    }
    /// The cursor can't be elsewhere: where that Mac's is, is that Mac's.
    var selectedTextRange: UITextRange? {
        get { stretch(chosen ?? end..<end) }
        set { chosen = newValue.flatMap { isOld($0) || $0.isEmpty ? nil : range($0) } }
    }
    var markedTextRange: UITextRange? { draft.isEmpty ? nil : stretch(fingers.typing.length..<end) }
    var markedTextStyle: [NSAttributedString.Key: Any]?
    func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        // (Over words that were chosen for it.)
        if draft.isEmpty, let chosen { write("", in: chosen) }
        draft = markedText ?? ""
    }
    func unmarkText() { if !draft.isEmpty { insertText(draft) } }

    var beginningOfDocument: UITextPosition { place(0) }
    var endOfDocument: UITextPosition { place(end) }
    func textRange(from: UITextPosition, to: UITextPosition) -> UITextRange? { Stretch(min(at(from), at(to))..<max(at(from), at(to)), number(from)) }
    func position(from: UITextPosition, offset: Int) -> UITextPosition? {
        let place = at(from) + offset
        return (0...end).contains(place) ? Place(place, number(from)) : nil
    }
    func position(from: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
        switch direction {
        case .left: position(from: from, offset: -offset)
        case .right: position(from: from, offset: offset)
        default: nil
        }
    }
    func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult { at(position) < at(other) ? .orderedAscending : at(position) > at(other) ? .orderedDescending : .orderedSame }
    func offset(from: UITextPosition, to: UITextPosition) -> Int { at(to) - at(from) }
    weak var inputDelegate: (any UITextInputDelegate)?
    private(set) lazy var tokenizer: any UITextInputTokenizer = UITextInputStringTokenizer(textInput: self)

    // Nobody sees it: every place is the same.
    func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? { direction == .left || direction == .up ? range.start : range.end }
    func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection) -> UITextRange? { nil }
    func baseWritingDirection(for position: UITextPosition, in direction: UITextStorageDirection) -> NSWritingDirection { .natural }
    func setBaseWritingDirection(_ writingDirection: NSWritingDirection, for range: UITextRange) {}
    func firstRect(for range: UITextRange) -> CGRect { bounds }
    func caretRect(for position: UITextPosition) -> CGRect { bounds }
    func selectionRects(for range: UITextRange) -> [UITextSelectionRect] { [] }
    func closestPosition(to point: CGPoint) -> UITextPosition? { endOfDocument }
    func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? { range.end }
    func characterRange(at point: CGPoint) -> UITextRange? { nil }

    // It is written as it is: that Mac corrects by itself what it corrects.
    var autocorrectionType = UITextAutocorrectionType.no
    var autocapitalizationType = UITextAutocapitalizationType.none
    var spellCheckingType = UITextSpellCheckingType.no
    var smartQuotesType = UITextSmartQuotesType.no
    var smartDashesType = UITextSmartDashesType.no
    var smartInsertDeleteType = UITextSmartInsertDeleteType.no
    var inlinePredictionType = UITextInlinePredictionType.no
    var writingToolsBehavior = UIWritingToolsBehavior.none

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
