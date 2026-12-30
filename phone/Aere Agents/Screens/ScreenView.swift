//
//  ScreenView.swift
//  Aere Agents
//
//  (Screen and terminal, 2026-12-29) The picture of a Mac's screen on its page, and the pad under it: what comes is drawn, what fingers do on it
//  goes to that Mac (ScreenFingers.swift).
//

import AereAgentKit
import AerePhoneKit
import SwiftUI
import UIKit

/// The picture, for what stands beside it on the page.
@MainActor
final class ScreenStage { weak var view: ScreenView? }

struct ScreenBox: UIViewRepresentable {
    let screen: PhoneScreen
    let stage: ScreenStage
    let isShown: Bool
    let isInUse: Bool
    let isWriting: Bool
    /// It is on a page of its own: a real keyboard writes there at once.
    let takesKeys: Bool
    /// 1: it has the whole upper half of an iPhone Duo that stands half open. In between: on the way.
    let fill: CGFloat
    @Binding var hasPicture: Bool
    @Binding var isClose: Bool

    func makeUIView(context: Context) -> ScreenView {
        let view = ScreenView(screen)
        view.canvas.onBroken = { [weak screen] in screen?.again() }
        view.onRoom = { [weak screen] in screen?.fit($0) }
        view.onPicture = { hasPicture = true }
        view.onClose = { isClose = $0 }
        screen.onPicture = { [weak view] in view?.show($0) }
        stage.view = view
        return view
    }

    func updateUIView(_ view: ScreenView, context: Context) {
        view.fill(fill)
        view.follow(isInUse: isInUse, isWriting: isWriting, takesKeys: takesKeys)
        guard !isShown, !screen.comesBack, view.canvas.size != nil else { return }
        // What was seen before isn't there any more.
        view.clear()
        Task { hasPicture = false }
    }

    static func dismantleUIView(_ view: ScreenView, coordinator: ()) { view.clear() }
}

/// The picture on its way to the edges and back, step by step: UIKit would be there at once, before the page is.
nonisolated struct ScreenBoxInMotion: View, Animatable {
    var fill: CGFloat
    let box: @MainActor (CGFloat) -> ScreenBox
    var animatableData: CGFloat {
        get { fill }
        set { fill = newValue }
    }
    @MainActor var body: some View { box(min(max(fill, 0), 1)) }
}

/// Under a picture that leaves room: a Mac's trackpad.
struct ScreenPad: UIViewRepresentable {
    let screen: PhoneScreen
    let stage: ScreenStage

    func makeUIView(context: Context) -> UIView {
        let view = ScreenPadView(screen)
        view.touch.onPointer = { [weak stage] in stage?.view?.follow($0) }
        view.touch.onTouch = { [weak stage] in stage?.view?.takeKeys() }
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

final class ScreenPadView: UIView {
    let touch: ScreenTouch

    init(_ screen: PhoneScreen) {
        touch = ScreenTouch(screen, isPad: true)
        super.init(frame: .zero)
        touch.stand(on: self)
        touch.isOn = true
        isAccessibilityElement = true
        accessibilityIdentifier = "screen.pad"
        accessibilityLabel = "Trackpad"
        accessibilityTraits = .allowsDirectInteraction
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { touch.leave() }
    }
}

/// The picture in the middle of its room, with a pen's line round it that stays as thin however close the person looks. Above the bend of a phone that
/// stands half open it goes from edge to edge instead, without a line, and stands on the bend as on a laptop's hinge.
final class ScreenView: UIView, UIScrollViewDelegate {
    let canvas = RemoteScreenCanvas()
    var onRoom: ((RemoteScreenSize) -> Void)?
    var onPicture: (() -> Void)?
    /// The person sees less than all of it.
    var onClose: ((Bool) -> Void)?
    private let screen: PhoneScreen
    private let scroll = UIScrollView(), picture = UIView()
    private let touch: ScreenTouch, keyboard: ScreenKeyboard
    private let twice = UITapGestureRecognizer()
    private var isInUse = false, isClose = false, isWriting = false
    /// It came closer by itself, for the keyboard: how close it was before.
    private var before: CGFloat?
    private var saying: Task<Void, Never>?
    /// At its smallest: as large as fits.
    private var fitted = CGSize.zero
    private var laidOut = CGSize.zero
    /// How far it is on the way from its frame (0) to the edges of the half above a bend (1).
    private var fill: CGFloat = 0
    private var laidFill: CGFloat = 0
    private var edge: CGFloat { 12 * (1 - fill) }
    /// So much of that half is in the bend itself (iOS: 40 points across, everywhere).
    private static let bend: CGFloat = 20

    init(_ screen: PhoneScreen) {
        self.screen = screen
        touch = ScreenTouch(screen, isPad: false)
        keyboard = ScreenKeyboard(screen.fingers)
        super.init(frame: .zero)
        scroll.delegate = self
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 10
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.clipsToBounds = false
        // (A press on that Mac's menu bar isn't one on the clock.)
        scroll.scrollsToTop = false
        picture.backgroundColor = .black
        picture.clipsToBounds = true
        picture.layer.cornerCurve = .continuous
        picture.isAccessibilityElement = true
        picture.accessibilityTraits = .image
        picture.accessibilityIdentifier = "screen.picture"
        picture.layer.addSublayer(canvas.layer)
        scroll.addSubview(picture)
        addSubview(scroll)
        addSubview(keyboard)
        touch.place = { [weak self] in self?.place($0) }
        touch.width = { [weak self] in self.map { $0.fitted.width * $0.scroll.zoomScale } ?? 0 }
        touch.onTouch = { [weak self] in self?.takeKeys() }
        touch.stand(on: scroll)
        twice.addTarget(self, action: #selector(tappedTwice))
        twice.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(twice)
        canvas.onSize = { [weak self] _ in self?.lay() }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ScreenView, _: UITraitCollection) in view.drawLine() }
        drawLine()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func fill(_ fill: CGFloat) {
        guard fill != self.fill else { return }
        self.fill = fill
        // (Close up it would show between the keys below.)
        clipsToBounds = fill > 0
        // (Not now: SwiftUI is in the middle of its own work.)
        laidOut = .zero
        setNeedsLayout()
    }

    // MARK: Using it

    func follow(isInUse: Bool, isWriting: Bool, takesKeys: Bool) {
        if isInUse != self.isInUse {
            self.isInUse = isInUse
            // (Two taps are a double click there. Closer is two fingers, or the menu.)
            twice.isEnabled = !isInUse
            picture.accessibilityTraits = isInUse ? .allowsDirectInteraction : .image
            followFingers()
        }
        self.isWriting = isWriting
        keyboard.follow(isInUse: isInUse, isWriting: isWriting, takesKeys: takesKeys)
    }

    /// Close up one finger moves the picture; else it is that Mac's.
    private func followFingers() {
        touch.isOn = isInUse
        touch.scrolls = !isClose
        scroll.panGestureRecognizer.minimumNumberOfTouches = isInUse && !isClose ? 2 : 1
    }

    func takeKeys() { keyboard.take() }

    /// Where on the display a finger is. Nil: beside the picture.
    private func place(_ point: CGPoint) -> RemotePoint? {
        let at = picture.convert(point, from: scroll), near: CGFloat = 14 / scroll.zoomScale
        guard fitted.width > 0, picture.bounds.insetBy(dx: -near, dy: -near).contains(at) else { return nil }
        return RemotePoint(min(max(at.x / fitted.width, 0), 1), min(max(at.y / fitted.height, 0), 1))
    }

    /// The pointer went on: it stays in sight.
    func follow(_ pointer: RemotePoint) {
        guard isClose, !scroll.isDragging, !scroll.isZooming else { return }
        let zoom = scroll.zoomScale, at = CGPoint(x: pointer.x * fitted.width * zoom, y: pointer.y * fitted.height * zoom)
        let around = CGSize(width: bounds.width * 0.36, height: bounds.height * 0.36)
        scroll.scrollRectToVisible(CGRect(x: at.x - around.width / 2, y: at.y - around.height / 2, width: around.width, height: around.height), animated: false)
    }

    /// As large as fits, or closer to where the pointer is.
    func toggleZoom() {
        let pointer = isInUse ? screen.fingers.pointer : RemotePoint(0.5, 0.5)
        zoom(at: CGPoint(x: pointer.x * fitted.width, y: pointer.y * fitted.height))
    }

    func show(_ new: RemotePicture) {
        let isFirst = canvas.size == nil
        canvas.show(new)
        if isFirst, canvas.size != nil { onPicture?() }
    }

    func clear() {
        canvas.clear()
        scroll.zoomScale = 1
        before = nil
        followZoom()
    }

    /// On a phone that lies on its side the keyboard leaves so little that nothing could be read: closer then, to where the person writes, and back.
    private func followKeyboard() {
        let isSmall = isInUse && isWriting && canvas.size != nil && fitted.width < bounds.width * 0.45
        guard isSmall != (before != nil) else { return }
        let now = scroll.zoomScale, filling = min(bounds.width / max(fitted.width, 1), scroll.maximumZoomScale), pointer = screen.fingers.pointer
        if isSmall {
            // (As close or closer, by the person's own fingers.)
            guard now < filling * 0.95 else { return }
            before = now
            comeClose(to: CGPoint(x: pointer.x * fitted.width, y: pointer.y * fitted.height), filling)
        } else if let before {
            self.before = nil
            // (All of it already: they want to see all of it.)
            guard now > 1.05 else { return }
            comeClose(to: CGPoint(x: pointer.x * fitted.width, y: pointer.y * fitted.height), before)
        }
    }

    private func followZoom() {
        let isClose = scroll.zoomScale > 1.05
        guard isClose != self.isClose else { return }
        self.isClose = isClose
        followFingers()
        // (It may be in the middle of SwiftUI's own work.)
        Task { [weak self] in self?.onClose?(isClose) }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { touch.leave() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidOut, bounds.width > 40, bounds.height > 40 else { return }
        laidOut = bounds.size
        // (The page moves it step by step. UIKit's own animation on top would leave the picture behind its frame.)
        UIView.performWithoutAnimation { lay() }
        // While the keyboard comes and the pad goes: not at every step.
        guard saying == nil else { return }
        guard screen.state != .off else { return sayRoom() }
        saying = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self else { return }
            saying = nil
            followKeyboard()
            sayRoom()
        }
    }

    private func lay() {
        let room = bounds.insetBy(dx: edge, dy: edge).size, shape = canvas.size ?? RemoteScreenSize(16, 10)
        let scale = min(room.width / CGFloat(shape.width), room.height / CGFloat(shape.height)), new = CGSize(width: CGFloat(shape.width) * scale, height: CGFloat(shape.height) * scale)
        // The same picture with more pixels moves nothing.
        if scroll.frame != bounds || laidFill != fill || abs(new.width - fitted.width) > 1 || abs(new.height - fitted.height) > 1 {
            // A finger that holds something is over another place all at once.
            if fitted.width > 0 { touch.leave() }
            laidFill = fill
            // What the person looks at stays in the middle.
            let zoom = scroll.zoomScale, middle = picture.convert(CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), from: scroll), old = fitted
            scroll.zoomScale = 1
            scroll.frame = bounds
            fitted = new
            picture.frame = CGRect(origin: .zero, size: new)
            scroll.contentSize = new
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            canvas.layer.frame = picture.bounds
            CATransaction.commit()
            scroll.zoomScale = zoom
            center()
            if zoom <= 1.05 { scroll.contentOffset = CGPoint(x: -scroll.contentInset.left, y: -scroll.contentInset.top) }
            if zoom > 1.05, old.width > 0, old.height > 0 {
                let at = CGPoint(x: middle.x / old.width * scroll.contentSize.width, y: middle.y / old.height * scroll.contentSize.height), inset = scroll.contentInset
                func bounded(_ start: CGFloat, _ least: CGFloat, _ most: CGFloat) -> CGFloat { min(max(start, least), max(least, most)) }
                scroll.contentOffset = CGPoint(x: bounded(at.x - bounds.width / 2, -inset.left, scroll.contentSize.width + inset.right - bounds.width),
                                               y: bounded(at.y - bounds.height / 2, -inset.top, scroll.contentSize.height + inset.bottom - bounds.height))
            }
        }
        center()
    }

    /// Smaller than its room: in the middle of it, or on the bend. It goes into the bend only where it needs the height.
    private func center() {
        let size = scroll.contentSize, side = max(edge, (bounds.width - size.width) / 2), left = bounds.height - size.height
        let top = max(edge, left / 2 + fill * (left / 2 - Self.bend))
        scroll.contentInset = UIEdgeInsets(top: top, left: side, bottom: max(edge, left - top), right: side)
        drawLine()
    }

    private func drawLine() {
        let zoom = scroll.zoomScale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.layer.cornerRadius = 12 * (1 - fill) / zoom
        picture.layer.borderWidth = 2 * (1 - fill) / zoom
        picture.layer.borderColor = UIColor(Color.ink).resolvedColor(with: traitCollection).cgColor
        // (Over the picture.)
        canvas.layer.zPosition = -1
        CATransaction.commit()
    }

    /// The pixels there are for all of it, also for what is out of sight now.
    private func sayRoom() {
        let size = CGSize(width: bounds.width - 2 * edge, height: bounds.height - 2 * edge), times = scroll.zoomScale * max(1, traitCollection.displayScale)
        onRoom?(RemoteScreenSize(Int(size.width * times), Int(size.height * times)).bounded)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { center() }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        followZoom()
        sayRoom()
    }

    @objc private func tappedTwice(_ tap: UITapGestureRecognizer) { zoom(at: tap.location(in: picture)) }

    /// All of it, or closer.
    private func zoom(at point: CGPoint) { comeClose(to: point, scroll.zoomScale < 1.05 ? 2.5 : 1) }

    private func comeClose(to point: CGPoint, _ times: CGFloat) {
        let isCalm = UIAccessibility.isReduceMotionEnabled
        // (Without a motion iOS doesn't say when it is through.)
        defer {
            if isCalm {
                followZoom()
                sayRoom()
            }
        }
        guard times > 1.05 else { return scroll.setZoomScale(1, animated: !isCalm) }
        let size = CGSize(width: bounds.width / times, height: bounds.height / times)
        scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: !isCalm)
    }
}
