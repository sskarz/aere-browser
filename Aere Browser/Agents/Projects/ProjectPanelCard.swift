//
//  ProjectPanelCard.swift
//  Aere Browser
//
//  (Context tab redesign, 2026-12-26) The window a project's settings and its marketplace open in, laid out as Aere's own
//  Settings: a column at the left to pick from, and at the right a page under its title, which scrolls.
//

import AppKit
import Foundation

class ProjectPanelCard: OverlayCardView {
    let closeButton: ScribbleIconButton
    /// The page.
    let scroll = NSScrollView()
    let document = FlippedView()

    init(identifier: String, label: String, title: String) {
        closeButton = ScribbleIconButton(glyph: .close, identifier: identifier + ".close", label: "Close")
        super.init(identifier: identifier, title: title)
        setAccessibilityLabel(label)
        titleLabel.lineBreakMode = .byTruncatingTail
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.horizontalScrollElasticity = .none
        scroll.documentView = document
        [closeButton, scroll].forEach(addSubview)
        keepsTabInside = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func closePressed() { if !staysOnClick() { onCancel?() } }

    /// × was pressed, or beside the card: true keeps it open (something in it isn't saved).
    func staysOnClick() -> Bool { leaveForm() }

    /// What was done is said over the window, not behind it.
    override var showsNoticesAbove: Bool { true }

    // MARK: Where things go

    static let inset: CGFloat = 12
    private static let edge: CGFloat = 1.5

    var sideRect: NSRect {
        let face = faceRect.insetBy(dx: Self.edge, dy: Self.edge)
        return NSRect(x: face.minX, y: face.minY, width: face.width < 760 ? 184 : 232, height: face.height)
    }

    var pageRect: NSRect {
        let face = faceRect.insetBy(dx: Self.edge, dy: Self.edge), side = sideRect
        return NSRect(x: side.maxX, y: face.minY, width: face.maxX - side.maxX, height: face.height)
    }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        NSSize(width: min(940, maxWidth), height: 700)
    }

    /// The room of the title's line, less what stands at its end.
    func layoutTitle(beside accessories: [NSView]) {
        let page = pageRect
        closeButton.frame = NSRect(x: page.maxX - 40, y: page.minY + 15, width: 28, height: 28)
        var right = closeButton.frame.minX - 10
        for view in accessories.reversed() where !view.isHidden {
            let size = view.intrinsicContentSize
            view.frame = NSRect(x: right - size.width, y: page.minY + 15 + (28 - size.height) / 2, width: size.width, height: size.height)
            right -= size.width + 8
        }
        let height = titleLabel.fittingSize.height, x = page.minX + SettingsMetrics.inset + 3
        titleLabel.frame = NSRect(x: x, y: page.minY + 16, width: max(0, right - x), height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance), seed = AereTheme.seed(for: identifier?.rawValue ?? "panel"), side = sideRect
        ScribbleCardPainter.drawCard(ctx, rect: faceRect, seed: seed, dark: dark, face: .settingsPaper)
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: faceRect.insetBy(dx: Self.edge, dy: Self.edge), cornerWidth: AereTheme.cornerRadius - 1,
                           cornerHeight: AereTheme.cornerRadius - 1, transform: nil))
        ctx.clip()
        ctx.setFillColor(AereTheme.Swatch.settingsSidebar.cgColor(dark: dark))
        ctx.fill(side)
        ctx.setFillColor(AereTheme.Swatch.settingsLine.cgColor(dark: dark))
        ctx.fill(CGRect(x: side.maxX - 1.5, y: side.minY, width: 1.5, height: side.height))
        ctx.restoreGState()
        ScribbleCardPainter.drawUnderline(ctx, under: titleLabel.frame, textWidth: titleLabel.attributedStringValue.size().width, seed: seed, dark: dark)
    }
}
