//
//  PagePull.swift
//  Aere Browser (iPhone)
//
//  Pulled down from its beginning, a page is loaded again: the line across its top bends under the finger and curls, the loops run along
//  it, and it snaps straight (`PhonePull`). iOS's own way of this has its grey wheel, and shows it behind the page's color.
//

import AereBrowserKit
import Foundation
import Observation
import SwiftUI
import UIKit
import WebKit

@Observable
final class PagePull {
    /// So far down that what is behind the clock is the Space's color.
    private(set) var isUnderClock = false
    /// How much further down than iOS has it a page is that says why there is none. (WebKit's is moved without SwiftUI.)
    private(set) var shift: CGFloat = 0
    @ObservationIgnored private weak var page: TabPage?
    @ObservationIgnored private weak var line: PullLine?
    /// What the clock takes at the top.
    @ObservationIgnored private var clock: CGFloat = 0
    @ObservationIgnored private var pull = PhonePull()
    /// How far iOS has the page down that says why there is none. Nil: that isn't on screen.
    @ObservationIgnored private var problem: CGFloat?
    /// (One that fails again at once has two of them for a moment.)
    @ObservationIgnored private var problemView: UUID?
    /// Decided when the finger comes.
    @ObservationIgnored private var isAllowed = false
    /// The page's first color, for what is above it while it is pulled.
    @ObservationIgnored private var above: UIColor?
    /// When the finger came the page was scrolled on: it couldn't be asked for that yet.
    @ObservationIgnored private var asksAgain = false
    /// Until this finger goes, or what it threw comes to rest, the page stays at its beginning: iOS would have it further down.
    @ObservationIgnored private var isBlocked = false
    /// How far the finger had gone when the page was at its beginning.
    @ObservationIgnored private var start: CGFloat = 0
    /// This finger had the page kept at its beginning, and when it last moved.
    @ObservationIgnored private var hasPulled = false
    @ObservationIgnored private var moved = 0.0
    @ObservationIgnored private var isSitesOwn = false
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private let tap = UIImpactFeedbackGenerator(style: .light)

    init(page: TabPage) { self.page = page }

    // MARK: The finger on a page

    func began(_ scroll: UIScrollView) {
        let past = scroll.contentOffset.y + scroll.contentInset.top
        start = scroll.panGestureRecognizer.translation(in: scroll.superview).y
        (isBlocked, hasPulled, asksAgain) = (false, false, past > 1)
        // (On its way home it goes on, under a finger that only reads.)
        began(height: scroll.bounds.height, reach: max(0, Self.reach(-past, of: scroll.bounds.height)), isReading: past > 1)
        if past < 600 { ask() }
    }

    /// After iOS has moved the page. That stays at its beginning from here on and is only drawn lower: what a website pins to the top
    /// would otherwise stay up there, under the line, and its scripts would hear of every point.
    func panned(_ scroll: UIScrollView) {
        let pan = scroll.panGestureRecognizer
        // (`ended` was here before, always so far.)
        if pull.phase == .held, [.ended, .cancelled, .failed].contains(pan.state) { ended(isCancelled: true) }
        guard page?.problem == nil, pan.state == .began || pan.state == .changed else { return }
        let along = pan.translation(in: scroll.superview).y, past = scroll.contentOffset.y + scroll.contentInset.top
        // (With two fingers it is made larger or smaller.)
        if scroll.isZooming || pan.numberOfTouches > 1 { return giveWay() }
        if pull.phase == .rest { start = along - Self.reach(-past, of: scroll.bounds.height) }
        drag(reach: along - start, x: pan.location(in: scroll.superview).x)
        keep(scroll)
        moved = CACurrentMediaTime()
        if pull.phase == .held { hasPulled = true }
    }

    /// Where the page was kept at its beginning before, iOS doesn't notice that the finger rested, and would let it roll on as fast as it was.
    func willEnd(_ scroll: UIScrollView, target: UnsafeMutablePointer<CGPoint>) {
        if hasPulled, scroll.contentOffset.y > -scroll.contentInset.top, CACurrentMediaTime() - moved > 0.1 { target.pointee.y = scroll.contentOffset.y }
    }

    /// True: it had moved, and is back at its beginning.
    @discardableResult func keep(_ scroll: UIScrollView) -> Bool {
        let top = -scroll.contentInset.top, isBelow = scroll.contentOffset.y < top
        guard page?.problem == nil, !scroll.isZooming, pull.phase == .held ? scroll.contentOffset.y != top : isBelow && (isBlocked || pull.phase != .rest) else { return false }
        scroll.contentOffset.y = top
        return true
    }

    /// `rolls`: iOS moves it on by itself.
    func ended(_ scroll: UIScrollView, rolls: Bool) {
        let pan = scroll.panGestureRecognizer
        isBlocked = rolls && (isBlocked || pull.phase != .rest)
        // (Thrown back up, it isn't meant to load.)
        ended(isCancelled: pan.state == .cancelled || pan.velocity(in: scroll.superview).y < -200)
    }

    func rested() { isBlocked = false }

    // MARK: The finger on what says why there is none

    /// `rubber`: how far iOS has it down. Less than 0: scrolled on.
    func problemMoved(_ rubber: CGFloat, height: CGFloat, isHeld: Bool, in view: UUID) {
        (problem, problemView) = (max(0, rubber), view)
        if isHeld { drag(reach: Self.reach(rubber, of: height), x: nil) } else if pull.phase != .rest { show() }
    }

    func problemHeld(_ isHeld: Bool, rubber: CGFloat, height: CGFloat) {
        if isHeld { began(height: height, reach: max(0, Self.reach(rubber, of: height)), isReading: rubber < -1) } else { ended() }
    }

    func problemGone(_ view: UUID, isHeld: Bool) {
        guard problemView == view else { return }
        if isHeld { ended(isCancelled: true) }
        problem = nil
        if shift != 0 { shift = 0 }
    }

    // MARK: Both

    /// How far a finger has gone past the beginning of what iOS has `rubber` below it. Less than 0: before it.
    private static func reach(_ rubber: CGFloat, of height: CGFloat) -> CGFloat { rubber > 0 ? CGFloat(PhonePull.reach(rubber: Double(rubber), height: Double(height))) : rubber }

    private func began(height: CGFloat, reach: CGFloat, isReading: Bool) {
        isAllowed = false
        guard let page, let line, line.bounds.width > 0 else { return }
        // What lies over a pinned tab goes when it is pulled down. And what the bar is busy with would be lost.
        isAllowed = !page.isFold && !page.isHiding && page.asking == nil && !page.isFinding && (!isSitesOwn || page.problem != nil)
        guard isAllowed else { return }
        if pull.phase == .rest {
            (pull.width, pull.height, pull.gap) = (line.bounds.width, height, max(70, Double(clock) + 33))
            pull.isCalm = UIAccessibility.isReduceMotionEnabled
        }
        if !isReading || pull.phase == .rest { pull.grab(reach: reach) }
    }

    private func drag(reach: CGFloat, x: CGFloat?) {
        guard isAllowed || pull.phase == .loading else { return }
        let wasArmed = pull.isArmed, old = pull.phase
        pull.hold(reach: reach, x: x.map { Double($0) }, time: CACurrentMediaTime())
        if pull.phase == .held, old != .held {
            tap.prepare()
            if asksAgain { ask() }
            asksAgain = false
        }
        if pull.isArmed, !wasArmed { tap.impactOccurred() }
        if pull.phase != .rest || old != .rest { show() }
    }

    /// The finger is still there, and wants something else.
    private func giveWay() {
        isAllowed = false
        guard pull.phase == .held else { return }
        isBlocked = true
        _ = pull.letGo(isCancelled: true, time: CACurrentMediaTime())
        show()
    }

    private func ended(isCancelled: Bool = false) {
        guard pull.phase != .rest else { return }
        let loads = pull.letGo(isCancelled: isCancelled, time: CACurrentMediaTime())
        show()
        if loads { page?.reload() }
    }

    // MARK: The page

    /// The new page is there, or none will come.
    func arrived() { pull.arrive() }

    /// It can be seen. Its first color goes on above it, for as long as it is still down.
    func drawn() {
        arrived()
        if pull.phase != .rest { ask() }
    }

    /// Another website: what the one before wanted doesn't count.
    func forgetSite() {
        isSitesOwn = false
        // (While it is down the color stays until the new page has said its own.)
        if pull.phase == .rest { above = nil }
    }

    /// A website that says so (`overscroll-behavior`) does this itself, or doesn't want it. And the color it begins with goes on above it, up to
    /// the line. Asked with each finger: both can change.
    private func ask() {
        guard let page, !page.isFold else { return }
        let commit = page.commits
        page.web.callAsyncJavaScript(Self.asks, in: nil, in: .corner) { [weak self] answer in
            guard let self, let page = self.page, page.commits == commit, let said = try? answer.get() as? [String: Any] else { return }
            if said["isAtTop"] as? Bool == true {
                above = (said["color"] as? [Double]).flatMap { $0.count == 3 ? UIColor(red: $0[0] / 255, green: $0[1] / 255, blue: $0[2] / 255, alpha: 1) : nil }
                if pull.phase != .rest { page.goesOnAbove(above) }
            }
            isSitesOwn = said["isOwn"] as? Bool ?? false
            if isSitesOwn { giveWay() }
        }
    }

    private static let asks = """
    const isOwn = [document.documentElement, document.body].some(one => one && /contain|none/.test(getComputedStyle(one).overscrollBehaviorY));
    const isAtTop = window.scrollY <= 2;
    let color = null;
    if (isAtTop) for (const one of document.elementsFromPoint(innerWidth / 2, 2)) {
      const style = getComputedStyle(one), parts = (style.backgroundColor.match(/^rgba?\\(([^)]+)\\)$/)?.[1] ?? "").split(/[ ,/]+/).map(Number);
      if (style.backgroundImage !== "none" || ["IMG", "VIDEO", "CANVAS"].includes(one.tagName)) break;
      if (parts.length < 3 || (parts[3] ?? 1) < 0.9) { if ((parts[3] ?? 1) > 0.1) break; continue; }
      color = parts.slice(0, 3);
      break;
    }
    return { isOwn, isAtTop, color };
    """

    // MARK: On screen

    func attach(_ line: PullLine, clock: CGFloat) {
        self.clock = clock
        guard self.line !== line else { return }
        self.line?.clear()
        self.line = line
        show()
    }

    /// It isn't on screen any more.
    func detach(_ line: PullLine) {
        guard self.line === line else { return }
        self.line = nil
        pull.clear()
        show()
    }

    /// The tabs came beside it, or the phone was turned.
    func resized() {
        guard pull.phase != .rest, let line, line.bounds.width > 0, abs(pull.width - line.bounds.width) > 0.5 else { return }
        pull.width = line.bounds.width
        show()
    }

    fileprivate func tick() {
        pull.step(to: CACurrentMediaTime())
        show()
    }

    private func show() {
        // (The page that says why there is none is still sprung back by iOS.)
        if page?.problem == nil || (problem ?? 0) <= 0.5 { pull.settle() }
        let isOn = pull.phase != .rest, place = pull.place
        if let page {
            // (What is in the scroll view, not the view itself: iOS measures the finger in that, and it would run away from under it.)
            let layer = page.web.scrollView.layer, isMoved = isOn && page.problem == nil && place > 0
            let move = isMoved ? CATransform3DMakeTranslation(0, place, 0) : CATransform3DIdentity
            if !CATransform3DEqualToTransform(layer.sublayerTransform, move) {
                layer.sublayerTransform = move
                // WebKit works out from where its view is how much of the page can be seen, and isn't told of this.
                if !isMoved { page.web.setNeedsLayout() }
            }
            // (While that fades, it still moves with the line.)
            if let problem {
                let new = isOn ? place - problem : 0
                if shift != new { shift = new }
            }
        }
        let isUnder = isOn && place > 34
        if isUnderClock != isUnder { isUnderClock = isUnder }
        if isOn { line?.draw(pull) } else { line?.clear() }
        guard isOn != (link != nil) else { return }
        page?.goesOnAbove(isOn ? above : nil)
        link?.invalidate()
        link = isOn ? PullClock.start(self) : nil
    }
}

/// (A display link keeps whoever it tells.)
private final class PullClock: NSObject {
    private weak var pull: PagePull?

    static func start(_ pull: PagePull) -> CADisplayLink {
        let clock = PullClock()
        clock.pull = pull
        let link = CADisplayLink(target: clock, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        return link
    }

    @objc private func tick(_ link: CADisplayLink) { if let pull { pull.tick() } else { link.invalidate() } }
}

// MARK: - The line

/// Over the page, as large as it.
struct PullTop: UIViewRepresentable {
    let page: TabPage
    /// As for WebKit's view: only one of two holders has it.
    let isIts: Bool
    let clock: CGFloat
    let look: PhoneLook
    @Environment(\.phoneScheme) private var phone

    func makeUIView(context: Context) -> PullLine { PullLine() }

    func updateUIView(_ line: PullLine, context: Context) {
        line.paint(look, phone: phone)
        guard isIts else { return }
        line.pull = page.pulling
        page.pulling.attach(line, clock: clock)
    }

    static func dismantleUIView(_ line: PullLine, coordinator: ()) { line.pull?.detach(line) }
}

/// Above the line is the Space's color, exactly as it is behind the page. (Drawn, not a hole in the page: that would cost WebKit's view a mask in every frame.)
final class PullLine: UIView {
    weak var pull: PagePull?
    private let above = UIView(), cut = CAShapeLayer(), ink = CAShapeLayer(), red = CAShapeLayer()
    private var paper: UIHostingController<PullPaper>?
    private var look: PhoneLook?
    private var phone = ColorScheme.light

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        clipsToBounds = true
        above.clipsToBounds = true
        above.layer.mask = cut
        addSubview(above)
        for (stroke, width) in [(ink, 2.6), (red, 3.2)] {
            stroke.fillColor = nil
            stroke.lineWidth = width
            (stroke.lineCap, stroke.lineJoin) = (.round, .round)
            layer.addSublayer(stroke)
        }
        clear()
    }
    required init?(coder: NSCoder) { nil }

    func paint(_ look: PhoneLook, phone: ColorScheme) {
        guard self.look != look || self.phone != phone else { return }
        (self.look, self.phone) = (look, phone)
        paper?.rootView = PullPaper(look: look, phone: phone)
        let traits = UITraitCollection(userInterfaceStyle: look.isDark(phone == .dark) ? .dark : .light)
        ink.strokeColor = UIColor(Color.ink).resolvedColor(with: traits).cgColor
        red.strokeColor = UIColor(Color.signal).resolvedColor(with: traits).cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        pull?.resized()
    }

    func clear() { for one in [above.layer, ink, red] where !one.isHidden { still { one.isHidden = true } } }

    func draw(_ pull: PhonePull) {
        layPaper()
        let ground = CGMutablePath(), line = CGMutablePath(), red = CGMutablePath(), points = pull.line.map { CGPoint(x: $0.x, y: $0.y) }
        line.addLines(between: points)
        // (What is inside a loop is above the line too: it turns the same way as all of this, so it stays filled.)
        ground.addLines(between: [CGPoint(x: -20, y: -40)] + points + [CGPoint(x: pull.width + 20, y: -40)])
        ground.closeSubpath()
        if let part = pull.redPart {
            var isOn = false
            for point in points {
                let isIn = part.contains(point.x)
                if isIn { if isOn { red.addLine(to: point) } else { red.move(to: point) } }
                isOn = isIn
            }
        }
        still {
            (cut.path, ink.path, self.red.path) = (ground, line, red)
            self.red.opacity = pull.isCalm ? Float(pull.red) : 1
            (above.isHidden, ink.isHidden, self.red.isHidden) = (false, false, false)
        }
    }

    /// The Space's color goes from one corner of the screen to the other, and its dots are counted from there.
    private func layPaper() {
        guard let window, let look else { return }
        let paper = self.paper ?? UIHostingController(rootView: PullPaper(look: look, phone: phone))
        if self.paper == nil {
            self.paper = paper
            paper.safeAreaRegions = []
            paper.view.backgroundColor = .clear
            above.addSubview(paper.view)
        }
        let start = convert(CGPoint.zero, to: window), place = CGRect(origin: CGPoint(x: -start.x, y: -start.y), size: window.bounds.size)
        still {
            above.frame = CGRect(x: 0, y: 0, width: bounds.width, height: min(bounds.height, 300))
            if paper.view.frame != place { paper.view.frame = place }
        }
    }

    /// Without the way that Core Animation would make up from one to the next.
    private func still(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        UIView.performWithoutAnimation(body)
        CATransaction.commit()
    }
}

/// As `SpaceGround`.
private struct PullPaper: View {
    let look: PhoneLook
    let phone: ColorScheme
    var body: some View {
        ZStack {
            SpacePaper(look: look)
            PaperDots().modifier(SpaceInk(look: look))
        }
        .environment(\.colorScheme, phone)
    }
}
