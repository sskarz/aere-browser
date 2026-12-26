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
    @ObservationIgnored private var rubber: CGFloat = 0
    /// Decided when the finger comes.
    @ObservationIgnored private var isAllowed = false
    @ObservationIgnored private var isSitesOwn = false
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private let tap = UIImpactFeedbackGenerator(style: .light)

    init(page: TabPage) { self.page = page }

    // MARK: The finger

    /// `height`: of what is scrolled.
    func began(rubber: CGFloat, height: CGFloat) {
        guard let page, let line, line.bounds.width > 0 else { return }
        self.rubber = max(0, rubber)
        // What lies over a pinned tab goes when it is pulled down. And what the bar is busy with would be lost.
        isAllowed = !page.isFold && !page.isHiding && page.asking == nil && !page.isFinding && !isSitesOwn
        guard isAllowed || pull.phase == .loading else { return }
        if pull.phase == .rest {
            (pull.width, pull.height, pull.gap) = (line.bounds.width, height, max(70, clock + 33))
            pull.isCalm = UIAccessibility.isReduceMotionEnabled
            tap.prepare()
        }
        pull.grab(rubber: self.rubber)
    }

    /// `rubber`: how far iOS has it below its beginning; less than 0: scrolled on. `x`: where the finger is, nil: nobody knows.
    func moved(rubber: CGFloat, x: CGFloat?, isHeld: Bool) {
        self.rubber = max(0, rubber)
        let isPull = isHeld && (isAllowed || pull.phase == .loading)
        guard isPull || pull.phase != .rest else { return }
        let now = CACurrentMediaTime(), wasArmed = pull.isArmed
        if isPull { pull.hold(rubber: self.rubber, scrolled: max(0, -rubber), x: x, time: now) } else { pull.step(to: now) }
        if pull.isArmed, !wasArmed { tap.impactOccurred() }
        show()
    }

    func ended(isCancelled: Bool = false) {
        guard pull.phase != .rest else { return }
        let loads = pull.letGo(isCancelled: isCancelled, time: CACurrentMediaTime())
        show()
        if loads { page?.reload() }
    }

    // MARK: The page

    /// The new page is drawn, or none will come.
    func arrived() { pull.arrive() }

    /// Another website: what the one before wanted doesn't count.
    func forgetSite() { isSitesOwn = false }

    /// A website that says so (`overscroll-behavior`) does this itself, or doesn't want it. Asked with each finger: it can say it later.
    func askSite() {
        guard let page, !page.isFold else { return }
        let commit = page.commits
        page.web.callAsyncJavaScript(Self.asks, in: nil, in: .corner) { [weak self] answer in
            guard let self, let page = self.page, page.commits == commit, let isOwn = try? answer.get() as? Bool, isOwn != isSitesOwn else { return }
            isSitesOwn = isOwn
            guard isOwn, pull.phase == .held else { return }
            isAllowed = false
            pull.giveWay(rubber: rubber, time: CACurrentMediaTime())
            show()
        }
    }

    private static let asks = "return [document.documentElement, document.body].some(one => one && /contain|none/.test(getComputedStyle(one).overscrollBehaviorY))"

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
        pull.settle(rubber: rubber)
        let isOn = pull.phase != .rest, place = pull.place(rubber: rubber), by = isOn ? place - rubber : 0
        if let page {
            // (What is in the scroll view, not the view itself: iOS measures the finger in that, and it would run away from under it.)
            let layer = page.web.scrollView.layer, move = by == 0 ? CATransform3DIdentity : CATransform3DMakeTranslation(0, by, 0)
            if !CATransform3DEqualToTransform(layer.sublayerTransform, move) { layer.sublayerTransform = move }
            let new = page.problem == nil ? 0 : by
            if shift != new { shift = new }
        }
        let isUnder = isOn && place > 34
        if isUnderClock != isUnder { isUnderClock = isUnder }
        if isOn { line?.draw(pull, rubber: rubber) } else { line?.clear() }
        guard isOn != (link != nil) else { return }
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

    func draw(_ pull: PhonePull, rubber: CGFloat) {
        layPaper()
        let ground = CGMutablePath(), line = CGMutablePath(), red = CGMutablePath(), points = pull.line(rubber: rubber).map { CGPoint(x: $0.x, y: $0.y) }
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
