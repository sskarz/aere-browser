//
//  SettingsSidebar.swift
//  Aere Browser
//
//  (Settings redesign) The left side of the Settings window: a search field, the "Aere Browser" row (About & Updates) and
//  the sections in three groups, each with its icon on a coloured tile. While something is typed in the field the sections
//  make room for the settings that match (`SettingsSearchHitButton`).
//    `aere.settings.search`, `.search.clear`     the field and its ×
//    `aere.settings.tab.<section>`               a section (radio button, value "selected" | "")
//    `aere.settings.searchHit.<control's id>`    a setting that matches
//    `aere.settings.searchNote`                  "No setting matches that."
//

import AppKit
import SwiftUI

/// Which group a section is in, and the colour of its tile.
enum SettingsSectionGroup: Int, CaseIterable {
    case about, browser, web, smartHelp

    var tile: AereTheme.Swatch {
        switch self {
        case .about, .browser: .settingsTileInk
        case .web: .settingsTileBlue
        case .smartHelp: .settingsTileMoss
        }
    }
}

/// A section's icon, drawn in a 16-point square.
enum SettingsIcon {
    case gear, window, tabs, magnifier, keyboard, lock, key, film, globe, sparkle, terminal, machines, sync
    // (A project's settings, 2026-12-26)
    case note, puzzle, folder, shield, star, briefcase, brush, chart, code, pen

    func path() -> CGPath {
        let path = CGMutablePath()
        func line(_ points: CGFloat...) {
            path.addLines(between: stride(from: 0, to: points.count, by: 2).map { CGPoint(x: points[$0], y: points[$0 + 1]) })
        }
        func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) { path.addEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)) }
        switch self {
        case .gear:
            // Six teeth, as on the iPhone (`PenIcon.gear`).
            circle(8, 8, 2)
            line(6.6, 3.6, 6.9, 1.5, 9.1, 1.5, 9.4, 3.6, 11.1, 4.5, 13.1, 3.8, 14.2, 5.7, 12.5, 7,
                 12.5, 9.1, 14.2, 10.1, 12.9, 12.2, 11.3, 11.4, 9.3, 12.5, 9.1, 14.4, 6.8, 14.4, 6.6, 12.4,
                 4.7, 11.4, 3, 12.1, 1.9, 10.2, 3.5, 9, 3.5, 7, 1.8, 5.7, 3.1, 3.8, 4.9, 4.6)
            path.closeSubpath()
        case .window:
            path.addRect(CGRect(x: 2, y: 3.5, width: 12, height: 9))
            line(6, 3.5, 6, 12.5)
        case .tabs:
            path.addRect(CGRect(x: 2, y: 4.5, width: 8, height: 6))
            path.addRect(CGRect(x: 6, y: 7.5, width: 8, height: 6))
        case .magnifier:
            circle(7, 7, 4.5)
            line(10.4, 10.4, 13.8, 13.8)
        case .keyboard:
            path.addRect(CGRect(x: 1.5, y: 4, width: 13, height: 8))
            for x: CGFloat in [4, 6.7, 9.4, 12] { line(x, 6.7, x + 0.1, 6.7) }
            line(5, 9.5, 11, 9.5)
        case .lock:
            path.addRect(CGRect(x: 3.5, y: 7.5, width: 9, height: 6))
            path.move(to: CGPoint(x: 5.5, y: 7.5))
            path.addLine(to: CGPoint(x: 5.5, y: 5))
            path.addArc(center: CGPoint(x: 8, y: 5), radius: 2.5, startAngle: .pi, endAngle: 0, clockwise: false)
            path.addLine(to: CGPoint(x: 10.5, y: 7.5))
        case .key:
            circle(5.3, 9, 2.8)
            line(7.6, 7.4, 13, 2.5)
            line(11, 4.4, 13, 6.4)
        case .film:
            path.addRect(CGRect(x: 2, y: 3.5, width: 12, height: 9))
            line(6.8, 6, 6.8, 10, 10.2, 8, 6.8, 6)
        case .globe:
            circle(8, 8, 6.2)
            line(1.8, 8, 14.2, 8)
            for side: CGFloat in [-4, 4] {
                path.move(to: CGPoint(x: 8, y: 1.8))
                path.addCurve(to: CGPoint(x: 8, y: 14.2), control1: CGPoint(x: 8 + side, y: 5.8), control2: CGPoint(x: 8 + side, y: 10.2))
            }
        case .sparkle:
            path.move(to: CGPoint(x: 7, y: 2.5))
            path.addCurve(to: CGPoint(x: 11.8, y: 7.3), control1: CGPoint(x: 7.6, y: 5.7), control2: CGPoint(x: 8.6, y: 6.7))
            path.addCurve(to: CGPoint(x: 7, y: 12.1), control1: CGPoint(x: 8.6, y: 7.9), control2: CGPoint(x: 7.6, y: 8.9))
            path.addCurve(to: CGPoint(x: 2.2, y: 7.3), control1: CGPoint(x: 6.4, y: 8.9), control2: CGPoint(x: 5.4, y: 7.9))
            path.addCurve(to: CGPoint(x: 7, y: 2.5), control1: CGPoint(x: 5.4, y: 6.7), control2: CGPoint(x: 6.4, y: 5.7))
            line(12.5, 10.5, 12.5, 13.9)
            line(10.8, 12.2, 14.2, 12.2)
        case .terminal:
            path.addRect(CGRect(x: 2, y: 3.5, width: 12, height: 9))
            line(4.5, 6.3, 6.5, 8, 4.5, 9.7)
            line(8.5, 10, 11.5, 10)
        case .machines:
            // A laptop, and a small Mac beside it.
            path.addRect(CGRect(x: 2.5, y: 4, width: 7.5, height: 5.5))
            line(1, 12, 10.5, 12)
            path.addRect(CGRect(x: 12, y: 8.5, width: 3, height: 3.5))
        case .sync:
            // Two arrows round in a circle.
            path.move(to: CGPoint(x: 13, y: 6.3))
            path.addCurve(to: CGPoint(x: 3.4, y: 5), control1: CGPoint(x: 11.6, y: 1.9), control2: CGPoint(x: 5.8, y: 1.2))
            line(3.2, 2, 3.2, 5, 6.2, 5)
            path.move(to: CGPoint(x: 3, y: 9.7))
            path.addCurve(to: CGPoint(x: 12.6, y: 11), control1: CGPoint(x: 4.4, y: 14.1), control2: CGPoint(x: 10.2, y: 14.8))
            line(12.8, 14, 12.8, 11, 9.8, 11)
        case .note:
            path.addRect(CGRect(x: 3.5, y: 2, width: 9, height: 12))
            line(5.8, 5.2, 10.2, 5.2)
            line(5.8, 8, 10.2, 8)
            line(5.8, 10.8, 8.4, 10.8)
        case .puzzle:
            line(2.5, 6, 5.6, 6)
            path.addArc(center: CGPoint(x: 7, y: 4.6), radius: 1.9, startAngle: .pi * 0.75, endAngle: .pi * 0.25, clockwise: false)
            path.addLine(to: CGPoint(x: 11, y: 6))
            path.addLine(to: CGPoint(x: 11, y: 8.6))
            path.addArc(center: CGPoint(x: 12.4, y: 10), radius: 1.9, startAngle: .pi * 1.25, endAngle: .pi * 0.75, clockwise: false)
            path.addLine(to: CGPoint(x: 11, y: 14))
            path.addLine(to: CGPoint(x: 2.5, y: 14))
            path.addLine(to: CGPoint(x: 2.5, y: 6))
        case .folder:
            line(2, 12.8, 2, 3.6, 6, 3.6, 7.6, 5.4, 14, 5.4, 14, 12.8, 2, 12.8)
        case .shield:
            path.move(to: CGPoint(x: 8, y: 1.8))
            path.addLine(to: CGPoint(x: 13, y: 3.6))
            path.addLine(to: CGPoint(x: 13, y: 7.6))
            path.addCurve(to: CGPoint(x: 8, y: 14.2), control1: CGPoint(x: 13, y: 11), control2: CGPoint(x: 10.8, y: 13.2))
            path.addCurve(to: CGPoint(x: 3, y: 7.6), control1: CGPoint(x: 5.2, y: 13.2), control2: CGPoint(x: 3, y: 11))
            path.addLine(to: CGPoint(x: 3, y: 3.6))
            path.closeSubpath()
            line(5.8, 7.8, 7.4, 9.5, 10.3, 6.2)
        case .star:
            let points = (0..<10).map { index -> CGPoint in
                let angle = CGFloat(index) * .pi / 5 - .pi / 2, radius: CGFloat = index.isMultiple(of: 2) ? 6.4 : 2.8
                return CGPoint(x: 8 + cos(angle) * radius, y: 8.4 + sin(angle) * radius)
            }
            path.addLines(between: points)
            path.closeSubpath()
        case .briefcase:
            path.addRect(CGRect(x: 2, y: 5, width: 12, height: 8.5))
            line(5.8, 5, 5.8, 2.8, 10.2, 2.8, 10.2, 5)
            line(2, 8.8, 14, 8.8)
        case .brush:
            line(13.4, 2.4, 7.4, 8.8)
            path.move(to: CGPoint(x: 7.4, y: 8.8))
            path.addCurve(to: CGPoint(x: 2.6, y: 13.4), control1: CGPoint(x: 4.4, y: 8.2), control2: CGPoint(x: 5, y: 12.6))
            path.addCurve(to: CGPoint(x: 7.4, y: 8.8), control1: CGPoint(x: 6.6, y: 14.6), control2: CGPoint(x: 9.4, y: 11.6))
        case .chart:
            line(2.4, 2.4, 2.4, 13.6, 13.8, 13.6)
            line(5.4, 11, 5.4, 8.4)
            line(8.4, 11, 8.4, 5.6)
            line(11.4, 11, 11.4, 3.4)
        case .code:
            line(5.4, 4.4, 1.8, 8, 5.4, 11.6)
            line(10.6, 4.4, 14.2, 8, 10.6, 11.6)
            line(9.2, 3, 6.8, 13)
        case .pen:
            line(2.6, 13.4, 3.4, 10.2, 11.2, 2.4, 13.6, 4.8, 5.8, 12.6, 2.6, 13.4)
            line(9.4, 4.2, 11.8, 6.6)
        }
        return path
    }

    func draw(_ ctx: CGContext, in rect: CGRect, swatch: AereTheme.Swatch, dark: Bool, line: CGFloat = 1.6) {
        var place = CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: rect.width / 16, y: rect.height / 16)
        guard let path = path().copy(using: &place) else { return }
        ScribbleFlat.stroke(ctx, path, swatch, width: line * rect.width / 16, dark: dark)
    }
}

/// What the sidebar's rows share: a soft light under the pointer, a card with an ink outline on the chosen one, and the keys
/// (Space or Return presses it, ↑ ↓ go to the next).
class SettingsSidebarButton: ScribbleDrawnButton {
    var isChosen = false { didSet { if isChosen != oldValue { needsDisplay = true } } }
    private(set) var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?
    /// ↑ (-1) or ↓ (1).
    var onMove: ((Int) -> Void)?

    init(identifier: String, label: String) {
        super.init(frame: .zero)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        ScribbleLabels.identify(self, identifier, label: label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    /// Space and Return press the focused row (a radio-role button otherwise leaves them to its cell).
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 125 where onMove != nil: onMove?(1)
        case 126 where onMove != nil: onMove?(-1)
        case 36, 76, 49: performClick(nil)
        default: super.keyDown(with: event)
        }
    }

    /// VoiceOver's press (the radio-button role would otherwise report no action).
    override func accessibilityPerformPress() -> Bool {
        performClick(nil)
        return true
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became, enclosingScrollView != nil { scrollToVisible(bounds) }
        return became
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&trackingArea, active: .activeInActiveApp)
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    func drawFace(_ ctx: CGContext, dark: Bool, radius: CGFloat) {
        let face = bounds.insetBy(dx: 1, dy: 1)
        let path = ScribblePen.roughRoundedRect(face, radius: radius, seed: AereTheme.seed(for: identifier?.rawValue ?? ""), wobble: 0.2, outline: false).cgPath
        if isChosen {
            ScribbleFlat.fill(ctx, path, .settingsCard, dark: dark)
            ScribbleFlat.stroke(ctx, path, .ink, width: ScribbleFlat.line, dark: dark)
        } else if isHovering || isHighlighted {
            ScribbleFlat.fill(ctx, path, .settingsHover, dark: dark)
        }
        if showsKeyboardFocus { ScribbleFlat.stroke(ctx, path, .accent, width: ScribbleFlat.focusLine, dark: dark) }
    }
}

/// A section of the sidebar.
final class SettingsTabButton: SettingsSidebarButton {
    let icon: SettingsIcon?
    let tabTitle: String
    private let tile: AereTheme.Swatch
    /// A line under the title (Aere's version, on the first row).
    private let detail: String?

    /// `icon` nil: Aere's own mark, on the taller first row.
    init(title: String, icon: SettingsIcon?, tile: AereTheme.Swatch, detail: String? = nil, identifier: String) {
        self.icon = icon
        self.tile = tile
        self.detail = detail
        tabTitle = title
        super.init(identifier: identifier, label: title)
        setAccessibilityRole(.radioButton)
        if let detail { setAccessibilityHelp(detail) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static let rowHeight: CGFloat = 32
    static let aboutHeight: CGFloat = 50
    var height: CGFloat { icon == nil ? Self.aboutHeight : Self.rowHeight }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        drawFace(ctx, dark: dark, radius: icon == nil ? 10 : 9)
        let textX: CGFloat
        if let icon {
            let box = CGRect(x: 8, y: bounds.midY - 11, width: 22, height: 22)
            ScribbleFlat.fill(ctx, CGPath(roundedRect: box, cornerWidth: 6, cornerHeight: 6, transform: nil), tile, dark: dark)
            icon.draw(ctx, in: box.insetBy(dx: 3.5, dy: 3.5), swatch: .settingsOnTile, dark: dark)
            textX = box.maxX + 9
        } else {
            let box = CGRect(x: 8, y: bounds.midY - 18, width: 36, height: 36)
            Self.drawMark(ctx, in: box, dark: dark)
            textX = box.maxX + 10
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: AereTheme.nsBodyFont(size: 13, weight: isChosen || detail != nil ? .bold : .semibold),
                                                         .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark)]
        let name = tabTitle as NSString, size = name.size(withAttributes: attributes)
        guard let detail else {
            let y = (bounds.midY - size.height / 2).rounded()
            name.draw(at: CGPoint(x: textX, y: y), withAttributes: attributes)
            if isChosen {
                // The one accent: a short red line under the chosen section's name.
                let line = ScribblePen.curve(through: ScribblePen.linePoints(from: CGPoint(x: textX, y: y + size.height + 0.5),
                                                                             to: CGPoint(x: textX + size.width, y: y + size.height + 0.5),
                                                                             seed: AereTheme.seed(for: tabTitle), wobble: 0.3)).cgPath
                ScribbleFlat.stroke(ctx, line, .accent, width: 2, dark: dark)
            }
            return
        }
        let small: [NSAttributedString.Key: Any] = [.font: AereTheme.nsBodyFont(size: 12, weight: .medium),
                                                    .foregroundColor: AereTheme.Swatch.settingsInkSecondary.resolved(dark: dark)]
        let detailHeight = (detail as NSString).size(withAttributes: small).height
        let y = bounds.midY - (size.height + detailHeight) / 2
        name.draw(at: CGPoint(x: textX, y: y), withAttributes: attributes)
        (detail as NSString).draw(with: CGRect(x: textX, y: y + size.height, width: bounds.width - textX - 6, height: detailHeight),
                                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: small)
    }

    /// Aere's mark: a window with the red cursor in it. The same in light and dark, like the app's icon.
    static func drawMark(_ ctx: CGContext, in rect: CGRect, dark: Bool) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: rect.minX, y: rect.minY)
        ctx.scaleBy(x: rect.width / 40, y: rect.height / 40)
        let plate = CGPath(roundedRect: CGRect(x: 2, y: 2, width: 36, height: 36), cornerWidth: 10, cornerHeight: 10, transform: nil)
        ScribbleFlat.fill(ctx, plate, .card, dark: false)
        ScribbleFlat.stroke(ctx, plate, .ink, width: 1.6, dark: dark)
        ScribbleFlat.stroke(ctx, CGPath(roundedRect: CGRect(x: 9, y: 11, width: 22, height: 19), cornerWidth: 4, cornerHeight: 4, transform: nil), .ink, width: 2.4, dark: false)
        let bar = CGMutablePath(), cursor = CGMutablePath()
        bar.addLines(between: [CGPoint(x: 9, y: 17), CGPoint(x: 31, y: 17)])
        cursor.addLines(between: [CGPoint(x: 15, y: 20.5), CGPoint(x: 15, y: 26.5)])
        ScribbleFlat.stroke(ctx, bar, .ink, width: 2.4, dark: false)
        ScribbleFlat.stroke(ctx, cursor, .accent, width: 2.6, dark: false)
    }
}

/// A setting that search found: its name, and its section under it.
final class SettingsSearchHitButton: SettingsSidebarButton {
    let pageID: String
    let rowID: String
    private let nameLabel: NSTextField
    private let sectionLabel: NSTextField

    init(pageID: String, rowID: String, name: String, section: String) {
        self.pageID = pageID
        self.rowID = rowID
        nameLabel = SettingsText.label(name)
        sectionLabel = SettingsText.note(section)
        super.init(identifier: "aere.settings.searchHit.\(rowID)", label: "\(name), \(section)")
        [nameLabel, sectionLabel].forEach {
            $0.setAccessibilityElement(false)
            addSubview($0)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    func height(forWidth width: CGFloat) -> CGFloat { plan(width: width, apply: false) }

    override func layout() {
        super.layout()
        _ = plan(width: bounds.width, apply: true)
    }

    private func plan(width: CGFloat, apply: Bool) -> CGFloat {
        var y: CGFloat = 6
        for label in [nameLabel, sectionLabel] {
            let height = SettingsText.height(label, width - 18)
            if apply { label.frame = NSRect(x: 9, y: y, width: width - 18, height: height) }
            y += height
        }
        return y + 6
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        drawFace(ctx, dark: AereTheme.Swatch.isDark(effectiveAppearance), radius: 9)
    }
}

/// The search field: a magnifier, the text, and × while there is any.
final class SettingsSearchField: FlippedDrawnView {
    let field = NSTextField(string: "")
    let clearButton = ScribbleIconButton(glyph: .close, identifier: "aere.settings.search.clear", label: "Clear Search")

    init() {
        super.init(frame: .zero)
        ScribbleLabels.makePlain(field, font: AereTheme.nsBodyFont(size: 13, weight: .medium), multiline: false, placeholder: "Search")
        ScribbleLabels.identify(field, "aere.settings.search", label: "Search settings")
        clearButton.isHidden = true
        [field, clearButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(field) }

    override func layout() {
        super.layout()
        let height = ceil(field.fittingSize.height)
        clearButton.frame = NSRect(x: bounds.width - 27, y: (bounds.height - 24) / 2, width: 24, height: 24)
        field.frame = NSRect(x: 28, y: ((bounds.height - height) / 2).rounded(), width: max(0, clearButton.frame.minX - 30), height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let path = CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerWidth: 8, cornerHeight: 8, transform: nil)
        ScribbleFlat.fill(ctx, path, .settingsCard, dark: dark)
        let isTyping = field.currentEditor() != nil
        ScribbleFlat.stroke(ctx, path, isTyping ? .ink : .settingsLine, width: ScribbleFlat.softLine, dark: dark)
        SettingsIcon.magnifier.draw(ctx, in: CGRect(x: 9, y: bounds.midY - 7, width: 14, height: 14), swatch: .ink, dark: dark)
    }
}

final class SettingsSidebarView: FlippedDrawnView, NSTextFieldDelegate {
    static let width: CGFloat = 228
    /// Under the window's three buttons.
    static let top: CGFloat = 44
    static let inset: CGFloat = 12
    static let fieldHeight: CGFloat = 30

    let searchField = SettingsSearchField()
    let tabButtons: [SettingsTabButton]
    private(set) var hits: [SettingsSearchHitButton] = []
    private let noHitsLabel = SettingsText.note("No setting matches that.")
    private let scroller = NSScrollView()
    private let list = SettingsListDocumentView()
    private let groupsOfTabs: [SettingsSectionGroup]
    /// Finds the settings that match (asked for every change of the text).
    var onSearch: ((String) -> [SettingsSearchHitButton])?
    /// The setting search last opened.
    var chosenHit: String? { didSet { hits.forEach { $0.isChosen = $0.rowID == chosenHit } } }

    var query: String { searchField.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(tabs: [(button: SettingsTabButton, group: SettingsSectionGroup)]) {
        tabButtons = tabs.map(\.button)
        groupsOfTabs = tabs.map(\.group)
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.settings.sidebar", label: "Sections")
        ScribbleLabels.identify(noHitsLabel, "aere.settings.searchNote")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        scroller.drawsBackground = false
        scroller.contentView.drawsBackground = false
        scroller.borderType = .noBorder
        scroller.hasVerticalScroller = true
        scroller.autohidesScrollers = true
        scroller.scrollerStyle = .overlay
        scroller.horizontalScrollElasticity = .none
        scroller.documentView = list
        searchField.field.delegate = self
        searchField.clearButton.target = self
        searchField.clearButton.action = #selector(clearPressed)
        for (index, button) in tabButtons.enumerated() {
            button.onMove = { [weak self] step in self?.moveTab(from: index, by: step) }
        }
        noHitsLabel.isHidden = true
        tabButtons.forEach(list.addSubview)
        list.addSubview(noHitsLabel)
        [searchField, scroller].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Search

    func controlTextDidChange(_ notification: Notification) { search() }
    func controlTextDidBeginEditing(_ notification: Notification) { searchField.needsDisplay = true }
    func controlTextDidEndEditing(_ notification: Notification) { searchField.needsDisplay = true }

    /// Lists what matches the text, or the sections while there is none.
    func search() {
        hits.forEach { $0.removeFromSuperview() }
        chosenHit = nil
        let isSearching = !query.isEmpty
        hits = isSearching ? onSearch?(query) ?? [] : []
        for (index, hit) in hits.enumerated() {
            hit.onMove = { [weak self] step in self?.moveHit(from: index, by: step) }
            list.addSubview(hit)
        }
        tabButtons.forEach { $0.isHidden = isSearching }
        noHitsLabel.isHidden = !isSearching || !hits.isEmpty
        searchField.clearButton.isHidden = searchField.field.stringValue.isEmpty
        needsLayout = true
        layoutSubtreeIfNeeded()
        list.scroll(.zero)
    }

    func clearSearch() {
        guard !searchField.field.stringValue.isEmpty else { return }
        searchField.field.stringValue = ""
        search()
    }

    @objc private func clearPressed() {
        clearSearch()
        window?.makeFirstResponder(searchField.field)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            guard let first: NSView = query.isEmpty ? tabButtons.first(where: \.isChosen) : hits.first else { return false }
            return window?.makeFirstResponder(first) ?? false
        case #selector(NSResponder.insertNewline(_:)):
            hits.first?.performClick(nil)
            return true
        case #selector(NSResponder.cancelOperation(_:)) where !control.stringValue.isEmpty:
            clearSearch()
            return true
        default: return false
        }
    }

    // MARK: Keys

    private func moveTab(from index: Int, by step: Int) {
        guard tabButtons.indices.contains(index + step) else { return }
        window?.makeFirstResponder(tabButtons[index + step])
        tabButtons[index + step].performClick(nil)
    }

    private func moveHit(from index: Int, by step: Int) {
        if index + step < 0 { window?.makeFirstResponder(searchField.field) }
        guard hits.indices.contains(index + step) else { return }
        window?.makeFirstResponder(hits[index + step])
    }

    // MARK: Layout and drawing

    override func layout() {
        super.layout()
        let inset = Self.inset, width = bounds.width - 2 * inset
        searchField.frame = NSRect(x: inset, y: Self.top, width: width, height: Self.fieldHeight)
        let top = searchField.frame.maxY + 12
        scroller.frame = NSRect(x: 0, y: top, width: bounds.width - 1, height: max(0, bounds.height - top))
        var y: CGFloat = 0
        if hits.isEmpty, noHitsLabel.isHidden {
            for (index, button) in tabButtons.enumerated() {
                if index > 0 { y += groupsOfTabs[index] == groupsOfTabs[index - 1] ? 1 : 11 }
                button.frame = NSRect(x: inset, y: y, width: width, height: button.height)
                y += button.height
            }
        }
        for hit in hits {
            let height = hit.height(forWidth: width)
            hit.frame = NSRect(x: inset, y: y, width: width, height: height)
            y += height + 1
        }
        if !noHitsLabel.isHidden {
            let height = SettingsText.height(noHitsLabel, width - 16)
            noHitsLabel.frame = NSRect(x: inset + 8, y: 8, width: width - 16, height: height)
            y = height + 16
        }
        list.frame = NSRect(x: 0, y: 0, width: scroller.contentSize.width, height: max(y + inset, scroller.contentSize.height))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setFillColor(AereTheme.Swatch.settingsSidebar.cgColor(dark: dark))
        ctx.fill(bounds)
        ctx.setFillColor(AereTheme.Swatch.settingsLine.cgColor(dark: dark))
        ctx.fill(CGRect(x: bounds.width - 1.5, y: 0, width: 1.5, height: bounds.height))
    }
}
