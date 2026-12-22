//
//  KeyTag.swift
//  Aere Browser
//
//  (Tips from Cue, docs/features/tips.md) The small tag that rises beside something that was clicked for the third time and
//  could have been done with a key: "⌘T does this too".
//    `aere.keyTag`
//

import AppKit

/// What has a key worth knowing. The raw value is stored with its counts: never change one.
enum KeyTag: String, CaseIterable {
    case newTab, closeTab, sidebar, reload, back, forward, library, reader, summary, group

    var shortcut: BrowserShortcut {
        switch self {
        case .newTab: .newTab
        case .closeTab: .closeTab
        case .sidebar: .toggleSidebar
        case .reload: .reload
        case .back: .back
        case .forward: .forward
        case .library: .showLibrary
        case .reader: .reader
        case .summary: .summarisePage
        case .group: .tidyTabs
        }
    }

    var words: String { self == .closeTab ? "closes the tab" : "does this too" }
}

final class KeyTagView: FlippedDrawnView {
    static let height: CGFloat = 34
    static let stay: TimeInterval = 2

    let key: KeyTag
    private let caps = KeyCapsView(height: 20)
    private let label: NSTextField
    var onGone: (() -> Void)?
    private var isLeaving = false

    init(_ tag: KeyTag) {
        key = tag
        label = ScribbleLabels.body(tag.words, size: 13, swatch: .ink, weight: .semibold)
        super.init(frame: .zero)
        wantsLayer = true
        caps.keys = AereMove.keys(of: tag.shortcut)
        ScribbleLabels.identify(self, "aere.keyTag", label: "\(CueCard.spoken(caps.keys)) \(tag.words)")
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        [caps, label].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var fittingWidth: CGFloat { 9 + caps.size.width + 7 + TipPaper.width(of: label) + 10 + 3 }

    /// Beside `place`, on the side with room; over it when it is as wide as the sidebar.
    static func frame(width: CGFloat, beside place: NSRect, in bounds: NSRect) -> NSRect {
        let gap: CGFloat = 8, y = min(max(4, place.midY - height / 2), bounds.height - height - 4)
        let x = place.maxX + gap + width <= bounds.width - 6 ? place.maxX + gap : max(6, place.minX - gap - width)
        return NSRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
    }

    func rise(beside place: NSRect, in root: NSView) {
        frame = Self.frame(width: fittingWidth, beside: place, in: root.bounds)
        root.addSubview(self)
        NSAccessibility.post(element: window ?? self, notification: .announcementRequested, userInfo: [
            .announcement: accessibilityLabel() ?? "", .priority: NSAccessibilityPriorityLevel.low.rawValue,
        ])
        if let plan = ToastMotion.plan(for: self), let layer {
            let soft = CAMediaTimingFunction(name: .easeOut)
            layer.add(ToastMotion.basic("opacity", from: 0, to: 1, duration: 0.16, timing: soft), forKey: "aere.keyTag.fade")
            if !plan.reduced {
                layer.add(ToastMotion.basic("transform.translation.y", from: 10, to: 0, duration: 0.34, timing: CAMediaTimingFunction(controlPoints: 0.3, 1.5, 0.5, 1)),
                          forKey: "aere.keyTag.rise")
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.stay) { [weak self] in self?.leave() }
    }

    func leave() {
        guard !isLeaving else { return }
        isLeaving = true
        let gone = { [weak self] in
            self?.removeFromSuperview()
            self?.onGone?()
        }
        guard ToastMotion.plan(for: self) != nil else { return gone() }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            animator().alphaValue = 0
        } completionHandler: { MainActor.assumeIsolated { gone() } }
    }

    override func layout() {
        super.layout()
        let size = caps.size
        caps.frame = NSRect(x: 9, y: (bounds.height - 3 - size.height) / 2, width: size.width, height: size.height)
        label.frame = NSRect(x: caps.frame.maxX + 7, y: (bounds.height - 3 - 18) / 2, width: TipPaper.width(of: label), height: 18)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        TipPaper.draw(ctx, in: bounds, dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }
}

/// The small paper of a key tag and a hover tip.
enum TipPaper {
    /// What `label` needs to say all of its words: its intrinsic width leaves out the cell's 2 pt a side ("does this t…").
    static func width(of label: NSTextField) -> CGFloat { ceil(label.fittingSize.width) }

    static func draw(_ ctx: CGContext, in bounds: NSRect, dark: Bool) {
        let paper = CGRect(x: 0.8, y: 0.8, width: bounds.width - 4.6, height: bounds.height - 4.6)
        ScribbleTexture.fillChecker(ctx, area: CGPath(roundedRect: paper.offsetBy(dx: 3, dy: 3), cornerWidth: 8, cornerHeight: 8, transform: nil),
                                    color: AereTheme.Swatch.ink.cgColor(dark: dark), cell: 1.5)
        let edge = CGPath(roundedRect: paper, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ScribbleFlat.fill(ctx, edge, .settingsCard, dark: dark)
        ScribbleFlat.stroke(ctx, edge, .ink, width: 1.5, dark: dark)
    }
}
