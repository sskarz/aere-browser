//
//  HoverTip.swift
//  Aere Browser
//
//  (Tips from Cue, docs/features/tips.md) What a button does, when the pointer rests on it: its words and its key after half a
//  second, and a moving picture of it when the pointer stays. In place of the plain tooltip on the buttons people see all day.
//    `aere.hoverTip`
//

import AppKit

struct HoverTip: Equatable {
    var words: String
    var keys: String
    /// Whose picture grows out of it.
    var move: AereMove?

    init(_ words: String, _ move: AereMove) {
        self.words = words
        keys = move.keys
        self.move = move
    }

    init(_ words: String, keys: BrowserShortcut) {
        self.words = words
        self.keys = AereMove.keys(of: keys)
    }
}

/// Watches the pointer over one button.
final class HoverTipArea: NSResponder {
    static let rest: TimeInterval = 0.5
    static let picture: TimeInterval = 1.5

    private(set) weak var view: NSView?
    private weak var root: NSView?
    private let tip: () -> HoverTip
    private var timer: Timer?
    private var shown: HoverTipView?
    private var area: NSTrackingArea?

    init(_ view: NSView, in root: NSView, tip: @escaping () -> HoverTip) {
        (self.view, self.root, self.tip) = (view, root, tip)
        super.init()
        (view as? HoverTipped)?.hasHoverTip = true
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        view.addTrackingArea(area)
        self.area = area
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit {
        timer?.invalidate()
        shown?.removeFromSuperview()
        if let area { view?.removeTrackingArea(area) }
    }

    override func mouseEntered(with event: NSEvent) {
        leave()
        wait(Self.rest) { [weak self] in self?.show() }
    }

    override func mouseExited(with event: NSEvent) { leave() }

    private func wait(_ seconds: TimeInterval, _ body: @escaping @MainActor () -> Void) {
        timer?.invalidate()
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in MainActor.assumeIsolated { body() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// The words, and the picture a little later (tests call it).
    func show() {
        guard let view, let root, let window = view.window, !view.isHiddenOrHasHiddenAncestor, shown == nil, !CaptureOverlayView.isPicking(in: window),
              (root as? BrowserRootView)?.overlay == nil else { return }
        let bubble = HoverTipView(tip())
        shown = bubble
        bubble.appear(at: root.convert(view.bounds, from: view), in: root)
        guard bubble.tip.move != nil else { return }
        wait(Self.picture) { [weak self] in self?.shown?.grow() }
    }

    var bubble: HoverTipView? { shown }

    func leave() {
        timer?.invalidate()
        timer = nil
        shown?.removeFromSuperview()
        shown = nil
    }
}

/// A button whose words are in a hover tip and not in a plain tooltip.
@MainActor
protocol HoverTipped: NSView {
    var hasHoverTip: Bool { get set }
}

final class HoverTipView: FlippedDrawnView {
    static let line: CGFloat = 33
    static let picture = NSSize(width: 224, height: 133)

    let tip: HoverTip
    private let label: NSTextField
    private let caps = KeyCapsView(height: 19)
    private(set) var stage: SettingsPictureStage?
    private var button = NSRect.zero

    init(_ tip: HoverTip) {
        self.tip = tip
        label = ScribbleLabels.body(tip.words, size: 13, swatch: .ink, weight: .semibold)
        super.init(frame: .zero)
        wantsLayer = true
        caps.keys = tip.keys
        caps.isHidden = tip.keys.isEmpty
        // VoiceOver has the button's own name and help.
        setAccessibilityElement(false)
        ScribbleLabels.identify(self, "aere.hoverTip")
        [label, caps].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var size: NSSize {
        let keys = caps.size.width
        let words = 11 + ceil(label.intrinsicContentSize.width) + 2 + (keys > 0 ? 9 + keys : 0) + 11 + 4
        guard stage != nil else { return NSSize(width: words, height: Self.line + 4) }
        return NSSize(width: max(words, Self.picture.width + 12 + 4), height: Self.line + Self.picture.height + 8 + 4)
    }

    /// Under the button, or over it when there is no room.
    static func frame(_ size: NSSize, at button: NSRect, in bounds: NSRect) -> NSRect {
        let x = min(max(6, button.midX - 22), max(6, bounds.width - size.width - 6))
        let under = button.maxY + 7
        let y = under + size.height <= bounds.height - 6 ? under : max(6, button.minY - 7 - size.height)
        return NSRect(x: x.rounded(), y: y.rounded(), width: ceil(size.width), height: size.height)
    }

    func appear(at button: NSRect, in root: NSView) {
        self.button = button
        frame = Self.frame(size, at: button, in: root.bounds)
        root.addSubview(self)
        if ToastMotion.plan(for: self) != nil {
            layer?.add(ToastMotion.basic("opacity", from: 0, to: 1, duration: 0.12, timing: CAMediaTimingFunction(name: .easeOut)), forKey: "aere.hoverTip.fade")
        }
    }

    /// The picture grows out of the words.
    func grow() {
        guard stage == nil, let move = tip.move, let root = superview else { return }
        let stage = SettingsPictureStage(frame: NSRect(x: 6, y: Self.line, width: Self.picture.width, height: Self.picture.height))
        stage.layer?.cornerRadius = 5
        self.stage = stage
        addSubview(stage)
        stage.show(move)
        let new = Self.frame(size, at: button, in: root.bounds)
        guard let plan = ToastMotion.plan(for: self), !plan.reduced else {
            frame = new
            return
        }
        stage.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.24
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 1.1, 0.5, 1)
            animator().frame = new
            stage.animator().alphaValue = 1
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 11, y: (Self.line - 18) / 2, width: ceil(label.intrinsicContentSize.width) + 2, height: 18)
        let keys = caps.size
        caps.frame = NSRect(x: bounds.width - 4 - 11 - keys.width, y: (Self.line - keys.height) / 2, width: keys.width, height: keys.height)
        stage?.frame = NSRect(x: ((bounds.width - 4 - Self.picture.width) / 2).rounded(), y: Self.line, width: Self.picture.width, height: Self.picture.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        TipPaper.draw(ctx, in: bounds, dark: dark)
        if let stage {
            ctx.saveGState()
            ScribbleFlat.fill(ctx, CGPath(roundedRect: stage.frame, cornerWidth: 5, cornerHeight: 5, transform: nil), .pictureStage, dark: dark)
            ctx.restoreGState()
        }
    }
}
