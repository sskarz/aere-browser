//
//  AgentsSideRows.swift
//  Aere Browser
//
//  (Agents redesign PR 3, 2026-12-14) The rows of a Space's Agents side: "+ New chat", a project (its stamp, name,
//  a red count when a thread needs the person, and on the open one its ··· menu), a chat outside projects (its agent's
//  logo, title, how long ago), a finished thread, "Archived · N". Notebook style, light and dark.
//

import AppKit
import Foundation
import SwiftUI

final class AgentsSideRowView: FlippedDrawnView, InlineRenamableRow {
    enum Leading: Equatable {
        case plus
        case icon(ProjectIcon)
        case agent(AgentPaneAgentKind)
        /// (Your Machines) By its raw kind: another machine may have one this Aere doesn't know.
        case logo(String)
        case archive
        /// (Your Machines) "Show more": its chevron points down, and up once they are all there.
        case more(isOpen: Bool)
        /// (Sync) A page on another device: its site's `favicon`, or this letter.
        case site(letter: String)
    }

    static let height: CGFloat = 32

    var onSelect: (() -> Void)?
    var menuProvider: (() -> NSMenu?)?
    var keysProvider: (() -> ItemRowKeys)?
    private let rename = SidebarRowRename()
    var isRenaming: Bool { rename.isActive }
    /// A rename ended (the section shows what changed meanwhile).
    var onRenameEnd: (() -> Void)?
    /// The open project's ··· button (nil on other rows).
    private(set) var moreButton: NSButton?
    var onMore: ((NSView) -> Void)?

    private let leading: Leading
    private let titleLabel: NSTextField
    private let detailLabel = ScribbleLabels.body("", size: 11, swatch: .inkSecondary)
    private let iconView = ProjectIconView()
    /// (Your Machines) On "Show more".
    private(set) var chevron: InkChevronView?
    /// (2026-12-25) A chat whose name is on its way: a pen instead of it.
    private var pen: AgentNamingPen?
    var isNaming = false {
        didSet {
            guard isNaming != oldValue else { return }
            titleLabel.isHidden = isNaming
            pen?.removeFromSuperview()
            pen = isNaming ? AgentNamingPen(frame: .zero) : nil
            if let pen { addSubview(pen) }
            needsLayout = true
        }
    }
    /// The name came just now: it writes itself in once the row is there.
    var writesTitle = false
    /// Of a `.site`.
    var favicon: NSImage? { didSet { if favicon !== oldValue { needsDisplay = true } } }
    let badge: Int
    let isSelected: Bool
    let faded: Bool
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?
    private let seed: Int

    init(leading: Leading, title: String, detail: String? = nil, badge: Int = 0, isSelected: Bool = false, faded: Bool = false,
         showsMore: Bool = false, identifier: String) {
        self.leading = leading
        self.badge = badge
        self.isSelected = isSelected
        self.faded = faded
        titleLabel = ScribbleLabels.body(title, size: 13, swatch: faded ? .inkSecondary : .ink, weight: isSelected ? .semibold : .medium)
        seed = AereTheme.seed(for: identifier + title)
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: Self.height))
        titleLabel.lineBreakMode = .byTruncatingTail
        detailLabel.stringValue = detail ?? ""
        detailLabel.alignment = .right
        addSubview(titleLabel)
        addSubview(detailLabel)
        if case .icon(let icon) = leading {
            iconView.icon = icon
            iconView.seed = seed
            iconView.faded = faded
            addSubview(iconView)
        }
        if case .more(let isOpen) = leading {
            let mark = InkChevronView(isOpen ? .up : .down, seed: seed)
            addSubview(mark)
            chevron = mark
        }
        if showsMore {
            let more = NSButton(title: "···", target: self, action: #selector(morePressed))
            more.isBordered = false
            more.font = AereTheme.nsBodyFont(size: 14, weight: .heavy)
            more.contentTintColor = AereTheme.Swatch.inkSecondary.nsColor
            ScribbleLabels.identify(more, "aere.project.menu", label: "Project options")
            more.toolTip = "Rename, folders, coordinator, archive"
            addSubview(more)
            moreButton = more
        }
        ScribbleLabels.identify(self, identifier, label: title)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityValue(badge > 0 ? "\(badge) need you" : isSelected ? "open" : "")
        toolTip = detail.map { "\(title)\n\($0)" } ?? title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var title: String { titleLabel.stringValue }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else { return nil }
        if let moreButton, moreButton.frame.contains(convert(point, from: superview)) { return moreButton }
        if let hit = super.hitTest(point), rename.takes(hit) { return hit }
        return self
    }

    func beginInlineRename(_ done: @escaping (String?) -> Void) {
        rename.begin(on: self, name: title, placeholder: "Name", covering: [titleLabel]) { [weak self] typed in
            done(typed)
            self?.onRenameEnd?()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        rename.rowWillMove(to: newWindow)
        super.viewWillMove(toWindow: newWindow)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&trackingArea, active: .activeInActiveApp)
    }

    private var pointerInside = false
    override func mouseEntered(with event: NSEvent) { pointerInside = true; refreshHoverForCapture() }
    override func mouseExited(with event: NSEvent) { pointerInside = false; refreshHoverForCapture() }
    func refreshHoverForCapture() { hovering = pointerInside && !CaptureOverlayView.isPicking(in: window) }
    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard !rename.isActive, bounds.contains(point) else { return }
        // The first click of a double-click has opened it already.
        if titleLabel.frame.contains(point), !isNaming, keysProvider?().handleDoubleClick(event) == true { return }
        onSelect?()
    }
    override func accessibilityPerformPress() -> Bool {
        onSelect?()
        return true
    }
    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }

    @objc private func morePressed() {
        guard let moreButton else { return }
        onMore?(moreButton)
    }

    private var badgeWidth: CGFloat { Self.badgeWidth(badge) }

    static func badgeWidth(_ count: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        let text = count > 99 ? "99+" : String(count)
        return max(18, ceil((text as NSString).size(withAttributes: [.font: AereTheme.nsBodyFont(size: 10.5, weight: .heavy)]).width) + 10)
    }

    override func layout() {
        super.layout()
        var right = bounds.width - 8
        if let moreButton {
            moreButton.frame = NSRect(x: right - 24, y: (bounds.height - 22) / 2, width: 26, height: 22)
            right -= 28
        }
        if badge > 0 { right -= badgeWidth + 6 }
        let detailWidth = detailLabel.stringValue.isEmpty ? 0 : min(80, ceil(detailLabel.attributedStringValue.size().width) + 10)
        detailLabel.frame = NSRect(x: right - detailWidth, y: (bounds.height - 15) / 2, width: detailWidth, height: 15)
        if detailWidth > 0 { right -= detailWidth + 6 }
        titleLabel.frame = NSRect(x: 34, y: (bounds.height - 17) / 2, width: max(0, right - 34), height: 17)
        pen?.frame = NSRect(x: 34, y: (bounds.height - 16) / 2, width: min(60, max(0, right - 34)), height: 16)
        if writesTitle, titleLabel.frame.width > 0, let run = InkSettle(in: self) {
            writesTitle = false
            titleLabel.writeIn(with: run)
            run.start()
        }
        let box: CGFloat = 26
        rename.box?.frame = NSRect(x: 26, y: (bounds.height - box) / 2, width: max(60, bounds.width - 32), height: box)
        iconView.frame = NSRect(x: 6, y: (bounds.height - 22) / 2, width: 22, height: 22)
        chevron?.frame = NSRect(x: 10, y: (bounds.height - InkChevronView.side) / 2, width: InkChevronView.side, height: InkChevronView.side)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if isSelected || hovering { Self.drawFace(bounds.insetBy(dx: 1, dy: 1), isSelected: isSelected, seed: seed, in: ctx, dark: dark) }
        let mark = CGRect(x: 9, y: (bounds.height - 16) / 2, width: 16, height: 16)
        switch leading {
        case .plus:
            let path = CGMutablePath()
            ScribblePen.stroke(path, CGPoint(x: mark.midX, y: mark.minY + 2), CGPoint(x: mark.midX, y: mark.maxY - 2), seed: seed)
            ScribblePen.stroke(path, CGPoint(x: mark.minX + 2, y: mark.midY), CGPoint(x: mark.maxX - 2, y: mark.midY), seed: seed &+ 1)
            ctx.addPath(path)
            ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.setLineWidth(AereTheme.line)
            ctx.setLineCap(.round)
            ctx.strokePath()
        case .agent, .logo:
            let kind = switch leading { case .agent(let kind): kind.rawValue; case .logo(let kind): kind; default: "" }
            if let logo = AgentBrandLogo.forAgent(kind) {
                ctx.saveGState()
                if faded { ctx.setAlpha(0.55) }
                logo.draw(in: mark, ctx: ctx, dark: dark)
                ctx.restoreGState()
            }
        case .archive:
            let box = mark.insetBy(dx: 1, dy: 2)
            ctx.addPath(ScribblePen.roughRoundedRect(box, radius: 3, seed: seed, wobble: 0.3, outline: true).cgPath)
            let path = CGMutablePath()
            ScribblePen.stroke(path, CGPoint(x: box.minX, y: box.minY + 4), CGPoint(x: box.maxX, y: box.minY + 4), seed: seed &+ 2)
            ctx.addPath(path)
            ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
            ctx.setLineWidth(1.2)
            ctx.strokePath()
        case .site(let letter):
            if let favicon {
                favicon.draw(in: mark, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
            } else { TabRowView.drawLetter(letter, in: mark, seed: seed, faded: false, ctx, dark: dark) }
        case .icon, .more:
            break
        }
        Self.drawBadge(badge, right: bounds.width - (moreButton == nil ? 8 : 36), midY: bounds.midY, seed: seed, in: ctx, dark: dark)
    }

    /// The card a row is while it is open or under the pointer.
    static func drawFace(_ face: CGRect, isSelected: Bool, seed: Int, in ctx: CGContext, dark: Bool) {
        ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 10, seed: seed, wobble: 0.5, outline: false).cgPath)
        ctx.setFillColor((isSelected ? AereTheme.Swatch.card : AereTheme.Swatch.paper).cgColor(dark: dark))
        ctx.fillPath()
        ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 10, seed: seed, wobble: 0.5, outline: true).cgPath)
        ctx.setStrokeColor((isSelected ? AereTheme.Swatch.ink : AereTheme.Swatch.inkSecondary).cgColor(dark: dark))
        ctx.setLineWidth(isSelected ? AereTheme.line : 1)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }

    /// How many things wait for the person, in red.
    static func drawBadge(_ count: Int, right: CGFloat, midY: CGFloat, seed: Int, in ctx: CGContext, dark: Bool) {
        guard count > 0 else { return }
        let text = count > 99 ? "99+" : String(count), width = badgeWidth(count)
        let pill = CGRect(x: right - width, y: midY - 9, width: width, height: 18)
        ctx.addPath(ScribblePen.roughRoundedRect(pill, radius: 9, seed: seed &+ 5, wobble: 0.3, outline: false).cgPath)
        ctx.setFillColor(AereTheme.Swatch.accent.cgColor(dark: dark))
        ctx.fillPath()
        let attributes: [NSAttributedString.Key: Any] = [.font: AereTheme.nsBodyFont(size: 10.5, weight: .heavy),
                                                         .foregroundColor: AereTheme.Swatch.onInk.resolved(dark: dark)]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: CGPoint(x: pill.midX - size.width / 2, y: pill.midY - size.height / 2), withAttributes: attributes)
    }

    /// "now", "5m", "3h", "Tue", "12 Dec", and "Dec 2025" from a year on.
    static func ago(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        if date == .distantPast { return "" }
        if seconds < 60 { return "now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m" }
        if seconds < 86_400 { return "\(Int(seconds / 3600))h" }
        let formatter = DateFormatter()
        formatter.dateFormat = seconds < 6 * 86_400 ? "EEE" : seconds < 365 * 86_400 ? "d MMM" : "MMM yyyy"
        return formatter.string(from: date)
    }
}
