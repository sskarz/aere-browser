//
//  ArtifactCoveragePill.swift
//  Aere Browser
//
//  (Artifact standards Phase 2) Quiet, muted viewer toolbar chip (e.g. `4/7`) shown ONLY when a project
//  Artifact Spec exists and items are missing. Clicking opens a calm checklist popover grouped by
//  Surfaces, Modes, States, and Sections. Zero clutter when complete or unconfigured.
//

import AereAgentKit
import AppKit

/// Muted pill button displayed beside the viewer caption when spec items are missing.
final class ArtifactCoveragePill: FlippedDrawnView {
    private let label = ScribbleLabels.body("", size: 11.5, swatch: .inkSecondary, weight: .semibold)
    private var isHovering = false
    private var tracking: NSTrackingArea?
    private(set) var coverage: RemoteArtifactCoverage?
    var onPress: ((NSView) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.artifact.coverage", label: "Spec coverage")
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp("Shows matched and missing project spec items")
        label.setAccessibilityElement(false)
        addSubview(label)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var preferredWidth: CGFloat { max(40, ceil(label.attributedStringValue.size().width) + 18) }

    func show(_ coverage: RemoteArtifactCoverage?) {
        self.coverage = coverage
        guard let coverage, !coverage.isComplete else {
            isHidden = true
            return
        }
        isHidden = false
        label.stringValue = coverage.pillText
        setAccessibilityValue("\(coverage.matched) of \(coverage.total) matched")
        toolTip = "Spec coverage (\(coverage.kind)): \(coverage.matched)/\(coverage.total) matched"
        needsLayout = true
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard !isHidden else { return }
        onPress?(self)
    }

    override func accessibilityPerformPress() -> Bool {
        guard !isHidden else { return false }
        onPress?(self)
        return true
    }

    func performClick(_ sender: Any?) { onPress?(self) }

    override func layout() {
        super.layout()
        let h = ceil(label.fittingSize.height)
        label.frame = NSRect(x: 9, y: (bounds.height - h) / 2, width: max(0, bounds.width - 18), height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !isHidden, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let box = bounds.insetBy(dx: 0.5, dy: 0.5)
        let pill = CGPath(roundedRect: box, cornerWidth: box.height / 2, cornerHeight: box.height / 2, transform: nil)
        ScribbleFlat.fill(ctx, pill, isHovering ? .rowPicked : .card, dark: dark)
        ScribbleFlat.stroke(ctx, pill, isHovering ? .inkSecondary : .inkFaint, width: 1, dark: dark)
    }
}

/// Calm popover checklist showing matched and missing spec items grouped by category.
final class ArtifactCoveragePopoverController: NSViewController {
    private let coverage: RemoteArtifactCoverage

    init(_ coverage: RemoteArtifactCoverage) {
        self.coverage = coverage
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let width: CGFloat = 256
        let maxHeight: CGFloat = 420
        let content = FlippedDrawnView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        content.wantsLayer = true
        let dark = AereTheme.Swatch.isDark(NSApp.effectiveAppearance)
        content.layer?.backgroundColor = AereTheme.Swatch.card.cgColor(dark: dark)

        let title = ScribbleLabels.body("\(coverage.kind.capitalized) spec · \(coverage.matched)/\(coverage.total)", size: 13, swatch: .ink, weight: .semibold)
        ScribbleLabels.identify(title, "aere.artifact.coverage.title")
        content.addSubview(title)

        var y: CGFloat = 14
        title.frame = NSRect(x: 14, y: y, width: width - 28, height: 18)
        y += 26

        let groups = [("surfaces", "Surfaces"), ("modes", "Modes"), ("states", "States"), ("sections", "Sections")]
        for (key, heading) in groups {
            let groupItems = coverage.items.filter { $0.group == key }
            guard !groupItems.isEmpty else { continue }
            let header = ScribbleLabels.body(heading.uppercased(), size: 10.5, swatch: .inkSecondary, weight: .semibold)
            header.frame = NSRect(x: 14, y: y, width: width - 28, height: 14)
            content.addSubview(header)
            y += 18
            for item in groupItems {
                let mark = NSImageView(frame: NSRect(x: 14, y: y + 1, width: 13, height: 13))
                mark.image = NSImage(systemSymbolName: item.matched ? "checkmark.circle.fill" : "circle", accessibilityDescription: item.matched ? "Matched" : "Missing")
                mark.contentTintColor = (item.matched ? AereTheme.Swatch.inkSecondary : AereTheme.Swatch.accent).nsColor
                mark.imageScaling = .scaleProportionallyDown
                let rowLabel = ScribbleLabels.body(item.name, size: 12.5, swatch: item.matched ? .inkSecondary : .ink, weight: item.matched ? .regular : .medium)
                rowLabel.lineBreakMode = .byTruncatingTail
                rowLabel.frame = NSRect(x: 33, y: y, width: width - 47, height: 16)
                content.addSubview(mark)
                content.addSubview(rowLabel)
                y += 20
            }
            y += 8
        }

        let contentHeight = max(60, y + 6)
        content.frame = NSRect(x: 0, y: 0, width: width, height: contentHeight)
        if contentHeight <= maxHeight {
            self.view = content
            return
        }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: maxHeight))
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = AereTheme.Swatch.card.resolved(dark: dark)
        scroll.autohidesScrollers = true
        scroll.documentView = content
        self.view = scroll
    }

    static func present(_ coverage: RemoteArtifactCoverage, from anchor: NSView) {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = ArtifactCoveragePopoverController(coverage)
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }
}
