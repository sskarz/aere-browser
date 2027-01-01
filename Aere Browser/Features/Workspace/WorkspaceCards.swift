//
//  WorkspaceCards.swift
//  Aere Browser
//
//  The overlay cards for M4: Space editor, profile switcher, profiles manager, archive drawer and the
//  rename card (folders). Each is an OverlayCardView (an in-window Scribble card) made of AppKit controls
//  with stable `aere.*` identifiers; the window controller fills them in and handles their callbacks.
//

import AppKit
import SwiftUI

// MARK: - Shared pieces

/// A row of Scribble chip buttons (Space themes, profiles). One is circled in red.
final class ChipRowView: NSView {
    private(set) var chips: [ScribbleNSButton] = []
    var onSelect: ((Int) -> Void)?

    init(identifier: String, label: String) {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: label)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    func setChips(_ items: [(title: String, identifier: String, face: AereTheme.Swatch?, label: AereTheme.Swatch?)]) {
        chips.forEach { $0.removeFromSuperview() }
        chips = items.enumerated().map { index, item in
            let chip = ScribbleNSButton.make(item.title, identifier: item.identifier, target: self,
                                             action: #selector(chipClicked(_:)))
            chip.look = .card
            chip.tag = index
            chip.faceSwatch = item.face
            chip.labelSwatch = item.label
            chip.setAccessibilityValue("")
            addSubview(chip)
            return chip
        }
        needsLayout = true
    }

    func select(_ index: Int?) {
        for (i, chip) in chips.enumerated() {
            chip.isCircled = i == index
            chip.setAccessibilityValue(i == index ? "selected" : "")
        }
    }

    @objc private func chipClicked(_ sender: NSButton) {
        select(sender.tag)
        onSelect?(sender.tag)
    }

    /// Height when wrapped into `width`.
    func height(forWidth width: CGFloat) -> CGFloat {
        layoutChips(width: width, apply: false)
    }

    @discardableResult
    private func layoutChips(width: CGFloat, apply: Bool) -> CGFloat {
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for chip in chips {
            let size = chip.intrinsicContentSize
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + 6
                rowHeight = 0
            }
            if apply { chip.frame = NSRect(x: x, y: y, width: size.width, height: size.height) }
            x += size.width + 6
            rowHeight = max(rowHeight, size.height)
        }
        return chips.isEmpty ? 0 : y + rowHeight
    }

    override func layout() {
        super.layout()
        layoutChips(width: bounds.width, apply: true)
    }
}

/// Small caption above a group of controls.
private func caption(_ text: String) -> NSTextField {
    ScribbleLabels.body(text, size: 11.5, swatch: .inkSecondary, weight: .semibold)
}

// MARK: - Space editor (a20 v3 · Option A · Live Tinted Studio Card)

/// Small uppercase section label matching `a20` v3 `.sec-lbl`.
private func studioSectionLabel(_ text: String) -> NSTextField {
    let label = ScribbleLabels.body(text.uppercased(), size: 10.5, swatch: .inkSecondary, weight: .bold)
    if let font = label.font {
        label.attributedStringValue = NSAttributedString(
            string: text.uppercased(),
            attributes: [.font: font, .foregroundColor: AereTheme.Swatch.inkSecondary.nsColor, .kern: 0.55]
        )
    }
    return label
}

/// Clickable 40 × 40 icon badge inside the Live Tinted Hero Preview Card.
final class SpaceHeroIconBadge: ScribbleDrawnButton {
    var iconValue: String? { didSet { needsDisplay = true } }
    var fallbackLetter: String = "S" { didSet { needsDisplay = true } }
    var usesDarkChrome = false { didSet { needsDisplay = true } }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 40, height: 40))
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        ScribbleLabels.identify(self, "aere.spaceHeroIconButton", label: "Space icon")
        toolTip = "Choose icon"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let sink: CGFloat = isHighlighted ? 1 : 0
        let face = bounds.insetBy(dx: 1, dy: 1).offsetBy(dx: 0, dy: sink)
        let fg = (usesDarkChrome ? AereTheme.Swatch.ink.cgColor(dark: true) : AereTheme.Swatch.ink.cgColor(dark: false))
        let fill = usesDarkChrome ? CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14)
                                  : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.34)
        let shape = ScribblePen.roughRoundedRect(face, radius: 11, seed: AereTheme.seed(for: "aere.spaceHeroIconButton"),
                                                 wobble: 0.4, outline: false).cgPath
        ctx.addPath(shape)
        ctx.setFillColor(fill)
        ctx.fillPath()
        let outline = ScribblePen.roughRoundedRect(face, radius: 11, seed: AereTheme.seed(for: "aere.spaceHeroIconButton"),
                                                   wobble: 0.4, outline: true).cgPath
        ctx.addPath(outline)
        ctx.setStrokeColor(fg)
        ctx.setLineWidth(1.6)
        ctx.strokePath()

        if let iconValue, !iconValue.isEmpty {
            SpaceIcon.draw(iconValue, in: face.insetBy(dx: 8, dy: 8), dark: usesDarkChrome, strokeColor: fg, strokeWidth: 2.15)
        } else {
            let dotSize: CGFloat = 10
            let dot = CGRect(x: face.midX - dotSize / 2, y: face.midY - dotSize / 2, width: dotSize, height: dotSize)
            ctx.setFillColor(fg)
            ctx.fillEllipse(in: dot)
        }
    }
}

/// Live tinted & grained hero preview card containing the clickable icon badge, inline editable serif italic
/// Space name, and quiet metadata subtitle (`a20` v3 Option A `.hero-card`).
final class SpaceHeroPreviewView: ScribbleDrawnView {
    let iconBadge = SpaceHeroIconBadge()
    let nameField = NSTextField(string: "")
    let metaLabel = ScribbleLabels.body("", size: 11, swatch: .inkSecondary, weight: .semibold)

    var previewTheme: SpaceTheme = .paper { didSet { refreshAppearanceAndPaint() } }
    var previewColor: SpaceColor? { didSet { refreshAppearanceAndPaint() } }
    var iconValue: String? {
        didSet { iconBadge.iconValue = iconValue }
    }
    var metaText: String = "" {
        didSet {
            metaLabel.stringValue = metaText
            metaLabel.setAccessibilityLabel(metaText)
        }
    }

    init(name: String, theme: SpaceTheme, color: SpaceColor?, icon: String?) {
        self.previewTheme = theme
        self.previewColor = color
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.spaceHeroPreview", label: "Space preview")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)

        let titleFont = AereTheme.nsTitleFont(size: 20, weight: .bold)
        ScribbleLabels.makePlain(nameField, font: titleFont, multiline: false, placeholder: "Space name")
        ScribbleLabels.identify(nameField, "aere.spaceNameInput", label: "Space name")
        nameField.cell?.sendsActionOnEndEditing = false
        nameField.stringValue = name
        ScribbleLabels.identify(metaLabel, "aere.spaceHeroMeta")

        iconBadge.iconValue = icon
        iconBadge.fallbackLetter = String(name.prefix(1)).uppercased()
        addSubview(iconBadge)
        addSubview(nameField)
        addSubview(metaLabel)
        refreshAppearanceAndPaint()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private var usesDarkChrome: Bool {
        let sysDark = AereTheme.Swatch.isDark(effectiveAppearance)
        if let previewColor { return previewColor.isDark(systemDark: sysDark) }
        return previewTheme == .ink || previewTheme == .red || previewTheme == .blue || previewTheme == .green || sysDark
    }

    private func refreshAppearanceAndPaint() {
        let dark = usesDarkChrome
        iconBadge.usesDarkChrome = dark
        let textColor = AereTheme.Swatch.ink.resolved(dark: dark)
        nameField.textColor = textColor
        nameField.placeholderAttributedString = NSAttributedString(
            string: "Space name",
            attributes: [.font: AereTheme.nsTitleFont(size: 20, weight: .bold),
                         .foregroundColor: textColor.withAlphaComponent(0.5)]
        )
        metaLabel.textColor = textColor.withAlphaComponent(0.76)
        setAccessibilityValue(previewColor?.summary ?? previewTheme.displayName)
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearanceAndPaint()
    }

    override func layout() {
        super.layout()
        let face = CGRect(x: 1, y: 1, width: max(1, bounds.width - 4), height: max(1, bounds.height - 4))
        iconBadge.frame = NSRect(x: face.minX + 12, y: face.midY - 20, width: 40, height: 40)
        let textX = iconBadge.frame.maxX + 11
        let textW = max(40, face.maxX - 12 - textX)
        nameField.frame = NSRect(x: textX, y: face.minY + 10, width: textW, height: 26)
        metaLabel.frame = NSRect(x: textX, y: nameField.frame.maxY + 1, width: textW, height: 15)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let sysDark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: "aere.spaceHeroPreview")
        let face = CGRect(x: 1, y: 1, width: max(1, bounds.width - 4), height: max(1, bounds.height - 4))
        let radius: CGFloat = 14

        // Checker shadow (2.5 pt offset matching a20 v3).
        let shadow = ScribblePen.roughRoundedRect(face.offsetBy(dx: 2.5, dy: 2.5), radius: radius, seed: seed,
                                                  wobble: 0.45, outline: false).cgPath
        ScribbleTexture.fillChecker(ctx, area: shadow, color: AereTheme.Swatch.ink.cgColor(dark: sysDark),
                                    cell: AereTheme.checkerCell)

        let body = ScribblePen.roughRoundedRect(face, radius: radius, seed: seed, wobble: 0.45, outline: false).cgPath
        ctx.saveGState()
        ctx.addPath(body)
        ctx.clip()
        if let previewColor {
            let colorDark = previewColor.isDark(systemDark: sysDark)
            SpaceBackdrop.fill(ctx, rect: face, canvas: face, color: previewColor, dark: colorDark,
                               scale: window?.backingScaleFactor ?? 2)
        } else {
            ctx.setFillColor(previewTheme.face.cgColor(dark: sysDark))
            ctx.fill(face)
            let dotColor = AereTheme.Swatch.ink.cgColor(dark: usesDarkChrome).copy(alpha: 0.08)!
            if let tile = ScribbleTexture.dots(dotColor, spacing: 14, dot: 1.3, scale: window?.backingScaleFactor ?? 2) {
                ctx.draw(tile, in: CGRect(x: face.minX, y: face.minY, width: 14, height: 14), byTiling: true)
            }
        }
        ctx.restoreGState()

        ctx.addPath(ScribblePen.roughRoundedRect(face, radius: radius, seed: seed, wobble: 0.45, outline: true).cgPath)
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: sysDark))
        ctx.setLineWidth(1.7)
        ctx.strokePath()
    }
}

/// Compact rounded pill button used in the Profile row (solid ink when selected, dashed outline for `+ New`).
final class SpaceProfilePillButton: ScribbleDrawnButton {
    let label: String
    let isDashedAdd: Bool
    var isChosen = false {
        didSet {
            guard isChosen != oldValue else { return }
            setAccessibilityValue(isChosen ? "selected" : "")
            needsDisplay = true
        }
    }

    init(label: String, identifier: String, isDashedAdd: Bool = false) {
        self.label = label
        self.isDashedAdd = isDashedAdd
        super.init(frame: .zero)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        ScribbleLabels.identify(self, identifier, label: isDashedAdd ? "New profile" : label)
        setAccessibilityValue("")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var intrinsicContentSize: NSSize {
        let font = AereTheme.nsBodyFont(size: 12.5, weight: .bold)
        let textW = (label as NSString).size(withAttributes: [.font: font]).width
        return NSSize(width: ceil(textW) + (isDashedAdd ? 22 : 24), height: 32)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let sink: CGFloat = isHighlighted ? 1 : 0
        let face = bounds.insetBy(dx: 1, dy: 1.5).offsetBy(dx: 0, dy: sink)
        let radius: CGFloat = 10
        let seed = AereTheme.seed(for: label)

        if isChosen && !isDashedAdd {
            let shadow = ScribblePen.roughRoundedRect(face.offsetBy(dx: 2, dy: 2), radius: radius, seed: seed,
                                                      wobble: 0.35, outline: false).cgPath
            ScribbleTexture.fillChecker(ctx, area: shadow, color: AereTheme.Swatch.ink.cgColor(dark: dark),
                                        cell: AereTheme.checkerCell)
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: radius, seed: seed, wobble: 0.35, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.fillPath()
        } else if !isDashedAdd {
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: radius, seed: seed, wobble: 0.35, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.16)!)
            ctx.fillPath()
        } else if isChosen {
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: radius, seed: seed, wobble: 0.35, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.25)!)
            ctx.fillPath()
        }

        let outline = ScribblePen.roughRoundedRect(face, radius: radius, seed: seed, wobble: 0.35, outline: true).cgPath
        ctx.saveGState()
        ctx.addPath(outline)
        if isDashedAdd && !isChosen {
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.setLineWidth(1.4)
        } else if isChosen {
            ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.setLineWidth(1.5)
        } else {
            ctx.setStrokeColor(AereTheme.Swatch.rule.cgColor(dark: dark))
            ctx.setLineWidth(1.2)
        }
        ctx.strokePath()
        ctx.restoreGState()

        let textColor: NSColor
        if isChosen && !isDashedAdd {
            textColor = AereTheme.Swatch.onInk.resolved(dark: dark)
        } else if isDashedAdd || isChosen {
            textColor = AereTheme.Swatch.ink.resolved(dark: dark)
        } else {
            textColor = AereTheme.Swatch.inkSecondary.resolved(dark: dark)
        }
        // simplicity:allow any_bag — AppKit NSString drawing requires [NSAttributedString.Key: Any]
        let attrs: [NSAttributedString.Key: Any] = [
            .font: AereTheme.nsBodyFont(size: 12.5, weight: .bold),
            .foregroundColor: textColor,
        ]
        let size = (label as NSString).size(withAttributes: attrs)
        (label as NSString).draw(at: CGPoint(x: face.midX - size.width / 2, y: face.midY - size.height / 2),
                                 withAttributes: attrs)
    }
}

/// Profile pills + dashed `+ New` button + collapsible inline creation bar (`aere.spaceProfilePicker`).
final class SpaceProfileBar: ScribbleDrawnView {
    private(set) var pills: [SpaceProfilePillButton] = []
    let newButton = SpaceProfilePillButton(label: "+ New", identifier: "aere.spaceProfileNewButton", isDashedAdd: true)
    let createBar = FlippedDrawnView()
    let newNameField = ScribbleFieldBox(identifier: "aere.spaceProfileNewNameInput", placeholder: "New profile name…")
    private(set) var addButton: ScribbleNSButton!
    private(set) var cancelButton: ScribbleNSButton!

    private(set) var isCreating = false
    var onSelect: ((Int) -> Void)?
    var onToggleCreate: ((Bool) -> Void)?
    var onAddProfile: ((String) -> Void)?

    init() {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.spaceProfilePicker", label: "Profile")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)

        newButton.target = self
        newButton.action = #selector(newClicked)
        addSubview(newButton)

        ScribbleLabels.identify(createBar, "aere.spaceProfileCreateBar", label: "New profile")
        createBar.isHidden = true
        newNameField.field.font = AereTheme.nsBodyFont(size: 12.5, weight: .semibold)
        addButton = .make("Add", identifier: "aere.spaceProfileNewAddButton", style: .primary, target: self,
                          action: #selector(addClicked))
        cancelButton = .make("×", identifier: "aere.spaceProfileNewCancelButton", target: self,
                             action: #selector(cancelClicked))
        cancelButton.setAccessibilityLabel("Cancel new profile")
        createBar.addSubview(newNameField)
        createBar.addSubview(addButton)
        createBar.addSubview(cancelButton)
        addSubview(createBar)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func setProfiles(_ names: [String], selectedIndex: Int?) {
        pills.forEach { $0.removeFromSuperview() }
        pills = names.enumerated().map { index, name in
            let pill = SpaceProfilePillButton(label: name, identifier: "aere.spaceProfileOption.\(name)")
            pill.tag = index
            pill.target = self
            pill.action = #selector(pillClicked(_:))
            pill.isChosen = index == selectedIndex
            addSubview(pill)
            return pill
        }
        needsLayout = true
    }

    func select(_ index: Int?) {
        for (i, pill) in pills.enumerated() { pill.isChosen = i == index }
    }

    func setCreating(_ creating: Bool) {
        guard isCreating != creating else { return }
        isCreating = creating
        createBar.isHidden = !creating
        newButton.isChosen = creating
        newButton.setAccessibilityValue(creating ? "expanded" : "")
        if creating {
            newNameField.field.stringValue = ""
        }
        needsLayout = true
        onToggleCreate?(creating)
    }

    @objc private func pillClicked(_ sender: SpaceProfilePillButton) {
        select(sender.tag)
        onSelect?(sender.tag)
    }

    @objc private func newClicked() { setCreating(!isCreating) }
    @objc private func addClicked() { onAddProfile?(newNameField.field.stringValue) }
    @objc private func cancelClicked() { setCreating(false) }

    func height(forWidth width: CGFloat) -> CGFloat {
        let pillsH = layoutPills(width: width, apply: false)
        return isCreating ? pillsH + 8 + 38 : pillsH
    }

    @discardableResult
    private func layoutPills(width: CGFloat, apply: Bool) -> CGFloat {
        let all = pills + [newButton]
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 32
        for button in all {
            let size = button.intrinsicContentSize
            if x > 0, x + size.width > width {
                x = 0
                y += rowH + 6
                rowH = 32
            }
            if apply { button.frame = NSRect(x: x, y: y, width: size.width, height: size.height) }
            x += size.width + 6
            rowH = max(rowH, size.height)
        }
        return y + rowH
    }

    override func layout() {
        super.layout()
        let pillsH = layoutPills(width: bounds.width, apply: true)
        if isCreating {
            createBar.frame = NSRect(x: 0, y: pillsH + 8, width: bounds.width, height: 38)
            let cancelW: CGFloat = 30
            let addSize = addButton.intrinsicContentSize
            cancelButton.frame = NSRect(x: bounds.width - cancelW, y: 2, width: cancelW, height: 34)
            addButton.frame = NSRect(x: cancelButton.frame.minX - 6 - addSize.width, y: 2,
                                     width: addSize.width, height: 34)
            newNameField.frame = NSRect(x: 0, y: 2, width: max(40, addButton.frame.minX - 6), height: 34)
        }
    }
}

/// Quiet delete button styled in red ink (`aere.spaceDeleteButton`).
final class SpaceQuietDeleteButton: ScribbleDrawnButton {
    private var isHovering = false { didSet { needsDisplay = true } }
    private var trackingArea: NSTrackingArea?

    init() {
        super.init(frame: .zero)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        ScribbleLabels.identify(self, "aere.spaceDeleteButton", label: "Delete Space")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var intrinsicContentSize: NSSize {
        let font = AereTheme.nsBodyFont(size: 12.5, weight: .bold)
        let w = ("Delete Space" as NSString).size(withAttributes: [.font: font]).width
        return NSSize(width: ceil(w) + 18, height: 32)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshHoverArea(&trackingArea)
    }
    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if isHovering || isHighlighted {
            let bg = ScribblePen.roughRoundedRect(bounds.insetBy(dx: 1, dy: 2), radius: 9,
                                                  seed: AereTheme.seed(for: "aere.spaceDeleteButton"),
                                                  wobble: 0.3, outline: false).cgPath
            ctx.addPath(bg)
            ctx.setFillColor(AereTheme.Swatch.accentTint.cgColor(dark: dark))
            ctx.fillPath()
        }
        // simplicity:allow any_bag — AppKit NSString drawing requires [NSAttributedString.Key: Any]
        let attrs: [NSAttributedString.Key: Any] = [
            .font: AereTheme.nsBodyFont(size: 12.5, weight: .bold),
            .foregroundColor: AereTheme.Swatch.accent.resolved(dark: dark),
        ]
        let text = "Delete Space" as NSString
        let size = text.size(withAttributes: attrs)
        text.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: attrs)
    }
}

// MARK: - Space editor

/// Unified New Space / Edit Space studio card (`a20` v3 Option A):
/// Live tinted & grained hero card with clickable icon badge + inline Space name,
/// Aere's original Scribble colour picker (no static theme text pills),
/// 48 cohesive hand-drawn ink icons across 3 paged rows (`< 1/3 >`) + quiet Emoji field,
/// Profile pills with inline `+ New` creation, and quiet Delete / Cancel / Save footer.
/// `aere.spaceEditorPopover`.
final class SpaceEditorCard: OverlayCardView, ErrorLabelCard {
    struct Result {
        var name: String
        var theme: SpaceTheme
        var profileID: UUID
        /// Custom Scribble colour (nil = preset `theme`).
        var color: SpaceColor?
        /// True when colour controls changed (or on creation with a custom colour).
        var updatesColor: Bool
        /// The chosen icon (one emoji or `sf:<symbol>`), nil for the plain dot.
        var icon: String?
    }

    let heroPreview: SpaceHeroPreviewView
    let colorControls: SpaceColorPickerControls
    let iconField = ScribbleFieldBox(identifier: "aere.spaceIconEmojiField", placeholder: "Emoji")
    let iconGrid: SpaceIconGridView
    private(set) var iconPrevButton: SpaceColorIconButton!
    private(set) var iconNextButton: SpaceColorIconButton!
    private let iconPageLabel = ScribbleLabels.body("1/3", size: 11, swatch: .inkSecondary, weight: .bold)
    let profileBar = SpaceProfileBar()

    private let iconCaption = studioSectionLabel("Icon")
    private let profileCaption = studioSectionLabel("Profile")
    let errorLabel = ScribbleLabels.body("", size: 11.5, swatch: .warningText)

    private let scrollView = NSScrollView()
    private let bodyView = FlippedDrawnView()
    private let footerSeparator = FlippedDrawnView()
    private(set) var saveButton: ScribbleNSButton!
    private(set) var cancelButton: ScribbleNSButton!
    private(set) var deleteButton: SpaceQuietDeleteButton?

    private var profiles: [(id: UUID, name: String)]
    private(set) var theme: SpaceTheme
    private(set) var currentColor: SpaceColor?
    private(set) var hasColorEdit = false
    private(set) var profileID: UUID
    private var chosenSymbol: String?
    private(set) var lastChangeFades = false

    /// Convenience alias for callers expecting a text field property.
    var nameField: NSTextField { heroPreview.nameField }

    var onSave: ((Result) -> Void)?
    var onDelete: (() -> Void)?
    /// Live preview callback as the user drags dots, picks a swatch, applies hex, or adjusts intensity/grain.
    var onPreviewColor: ((SpaceTheme, SpaceColor?, Bool) -> Void)?
    /// Creates a new profile inline; throws `WorkspaceError` on empty/duplicate/too-long names.
    var onCreateProfile: ((String) throws -> (id: UUID, name: String))?
    /// Fired when the card leaves the window, however it went (so callers can drop any live preview).
    var onClosed: (() -> Void)?

    init(title: String, name: String, theme: SpaceTheme, color: SpaceColor? = nil, icon: String? = nil,
         profileID: UUID, profiles: [(id: UUID, name: String)], canDelete: Bool) {
        self.profiles = profiles
        self.theme = theme
        self.currentColor = color?.normalized
        self.profileID = profileID

        let initialSymbol = icon.flatMap(SpaceIcon.symbolName(of:)).flatMap(SpaceIcon.inkID(for:))
        self.chosenSymbol = initialSymbol
        heroPreview = SpaceHeroPreviewView(name: name, theme: theme, color: color?.normalized, icon: icon)
        colorControls = SpaceColorPickerControls(color: color?.normalized, padHeight: 196)
        iconGrid = SpaceIconGridView(initialPage: SpaceIcon.page(containing: initialSymbol))
        super.init(identifier: "aere.spaceEditorPopover", title: title)
        showsTitle = false

        heroPreview.nameField.delegate = self
        heroPreview.iconBadge.target = self
        heroPreview.iconBadge.action = #selector(heroIconClicked)

        colorControls.onChange = { [weak self] next, fades in
            guard let self else { return }
            self.currentColor = next
            self.hasColorEdit = true
            self.lastChangeFades = fades
            self.heroPreview.previewColor = next
            self.refreshHeroMeta()
            self.onPreviewColor?(self.theme, next, fades)
        }

        iconField.field.font = AereTheme.nsBodyFont(size: 11.5, weight: .semibold)
        iconField.field.alignment = .center
        iconField.field.delegate = self
        if let icon {
            if initialSymbol != nil {
                iconGrid.selected = initialSymbol
            } else {
                iconField.field.stringValue = icon
                iconGrid.hasCustomEmoji = true
            }
        }
        iconGrid.selected = chosenSymbol
        iconGrid.onChoose = { [weak self] symbol in
            guard let self else { return }
            self.chosenSymbol = symbol
            self.iconGrid.selected = symbol
            self.iconGrid.hasCustomEmoji = false
            self.iconField.field.stringValue = ""
            self.heroPreview.iconValue = symbol.map(SpaceIcon.symbolValue)
        }
        iconGrid.onPageChange = { [weak self] _ in self?.refreshIconPager() }

        iconPrevButton = SpaceColorIconButton(.chevronLeft, identifier: "aere.spaceIconPagePrevious",
                                              label: "Previous icons", target: self, action: #selector(previousIconPage))
        iconNextButton = SpaceColorIconButton(.chevronRight, identifier: "aere.spaceIconPageNext",
                                              label: "Next icons", target: self, action: #selector(nextIconPage))
        ScribbleLabels.identify(iconPageLabel, "aere.spaceIconPageLabel")
        iconPageLabel.alignment = .center
        refreshIconPager()

        profileBar.setProfiles(profiles.map(\.name), selectedIndex: profiles.firstIndex { $0.id == profileID })
        profileBar.newNameField.field.delegate = self
        profileBar.onSelect = { [weak self] index in
            guard let self, self.profiles.indices.contains(index) else { return }
            self.profileID = self.profiles[index].id
            self.refreshHeroMeta()
        }
        profileBar.onToggleCreate = { [weak self] creating in
            guard let self else { return }
            if creating {
                self.showError(nil)
                self.focus(self.profileBar.newNameField.field)
            }
            self.relayoutCard()
        }
        profileBar.onAddProfile = { [weak self] raw in self?.createInlineProfile(raw) }

        ScribbleLabels.identify(errorLabel, "aere.spaceEditorError")
        errorLabel.isHidden = true

        saveButton = .make("Save", identifier: "aere.spaceSaveButton", style: .primary, target: self,
                           action: #selector(saveClicked))
        cancelButton = .make("Cancel", identifier: "aere.spaceCancelButton", target: self, action: #selector(cancelClicked))
        if canDelete {
            let del = SpaceQuietDeleteButton()
            del.target = self
            del.action = #selector(deleteClicked)
            deleteButton = del
        }

        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.documentView = bodyView
        scrollView.scrollerStyle = .overlay

        [heroPreview, colorControls, iconCaption, iconPrevButton, iconPageLabel, iconNextButton, iconField, iconGrid,
         profileCaption, profileBar, errorLabel].forEach(bodyView.addSubview)

        [scrollView, footerSeparator, saveButton, cancelButton].forEach(addSubview)
        if let deleteButton { addSubview(deleteButton) }

        refreshHeroMeta()
        onSubmit = { [weak self] in self?.saveClicked() }
        focus(heroPreview.nameField)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var acceptsFirstResponder: Bool { true }

    override func overlayDidDismiss() { onClosed?() }

    override func leaveForm() -> Bool {
        if profileBar.isCreating {
            profileBar.setCreating(false)
            focus(heroPreview.nameField)
            return true
        }
        return false
    }

    /// Keeps `heroPreview` subtitle concise (Rule 8): e.g. `"Personal · Auto · 2 colours"`.
    private func refreshHeroMeta() {
        let profileName = profiles.first { $0.id == profileID }?.name ?? "Personal"
        if let c = currentColor {
            let count = c.stops.count == 1 ? "1 colour" : "\(c.stops.count) colours"
            heroPreview.metaText = "\(profileName) · \(c.mode.displayName) · \(count)"
        } else {
            heroPreview.metaText = "\(profileName) · \(theme.displayName)"
        }
    }

    private func refreshIconPager() {
        iconPageLabel.stringValue = "\(iconGrid.page + 1)/\(SpaceIcon.pageCount)"
        iconPrevButton.isEnabled = iconGrid.page > 0
        iconNextButton.isEnabled = iconGrid.page < SpaceIcon.pageCount - 1
    }

    @objc private func previousIconPage() { iconGrid.showPage(iconGrid.page - 1) }
    @objc private func nextIconPage() { iconGrid.showPage(iconGrid.page + 1) }
    @objc private func heroIconClicked() {
        let targetPage = SpaceIcon.page(containing: chosenSymbol)
        if iconGrid.page != targetPage { iconGrid.showPage(targetPage) }
        focus(iconField.field)
    }

    private func createInlineProfile(_ raw: String) {
        guard let onCreateProfile else { return }
        do {
            let created = try onCreateProfile(raw)
            profiles.append(created)
            profileID = created.id
            profileBar.setProfiles(profiles.map(\.name), selectedIndex: profiles.count - 1)
            profileBar.setCreating(false)
            showError(nil)
            refreshHeroMeta()
            relayoutCard()
        } catch {
            showError(error.localizedDescription)
            relayoutCard()
        }
    }

    /// The icon the fields hold: a typed emoji wins over a chosen symbol; nil for none.
    private var iconChoice: (value: String?, valid: Bool) {
        let typed = iconField.field.stringValue
        if !Workspace.cleanedName(typed).isEmpty {
            let cleaned = SpaceIcon.clean(typed)
            return (cleaned, cleaned != nil)
        }
        return (chosenSymbol.map(SpaceIcon.symbolValue), true)
    }

    private var result: Result {
        Result(name: heroPreview.nameField.stringValue, theme: theme, profileID: profileID,
               color: currentColor, updatesColor: hasColorEdit, icon: iconChoice.value)
    }

    @objc private func saveClicked() {
        guard iconChoice.valid else {
            showError("The icon must be a single emoji, or pick a symbol.")
            relayoutCard()
            return
        }
        onSave?(result)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        if field === heroPreview.nameField {
            heroPreview.iconBadge.fallbackLetter = String(field.stringValue.prefix(1)).uppercased()
        } else if field === iconField.field {
            let hasText = !field.stringValue.isEmpty
            if hasText {
                chosenSymbol = nil
                iconGrid.selected = nil
            }
            iconGrid.hasCustomEmoji = hasText
            if let cleaned = SpaceIcon.clean(field.stringValue) {
                heroPreview.iconValue = cleaned
            } else if !hasText {
                heroPreview.iconValue = nil
            }
        }
    }

    override func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if control === profileBar.newNameField.field, commandSelector == #selector(NSResponder.insertNewline(_:)) {
            createInlineProfile(profileBar.newNameField.field.stringValue)
            return true
        }
        return super.control(control, textView: textView, doCommandBy: commandSelector)
    }

    @objc private func cancelClicked() { onCancel?() }
    @objc private func deleteClicked() { onDelete?() }

    private func relayoutCard() {
        needsLayout = true
        superview?.needsLayout = true
    }

    private static let cardWidth: CGFloat = 404
    private static let innerPad: CGFloat = 16
    private static let heroHeight: CGFloat = 66
    private static let footerHeight: CGFloat = 52
    private static let sectionGap: CGFloat = 10

    private func bodyContentHeight(forWidth width: CGFloat) -> CGFloat {
        var h: CGFloat = 12
        h += Self.heroHeight + Self.sectionGap
        h += colorControls.preferredHeight(forWidth: width) + Self.sectionGap
        h += 24 + 5 + SpaceIconGridView.height + Self.sectionGap
        h += 16 + 5 + profileBar.height(forWidth: width) + 10
        if !errorLabel.isHidden { h += 22 }
        return h
    }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let off = AereTheme.shadowOffset
        let width = min(Self.cardWidth, maxWidth)
        let inner = max(200, width - 2 * Self.innerPad - off - 2)
        let maxHeight = (window?.contentView?.bounds.height ?? 820) - 48
        let total = 1 + bodyContentHeight(forWidth: inner) + Self.footerHeight + off + 2
        return NSSize(width: width, height: min(total, max(360, maxHeight)))
    }

    override func layout() {
        super.layout()
        let face = faceRect
        let footerTop = face.maxY - Self.footerHeight
        scrollView.frame = NSRect(x: face.minX + 1, y: face.minY + 1, width: face.width - 2,
                                  height: max(100, footerTop - face.minY - 1))

        let innerW = max(160, scrollView.contentSize.width - 2 * Self.innerPad)
        var y: CGFloat = 12
        let x = Self.innerPad

        heroPreview.frame = NSRect(x: x, y: y, width: innerW, height: Self.heroHeight)
        y += Self.heroHeight + Self.sectionGap

        let pickerH = colorControls.preferredHeight(forWidth: innerW)
        colorControls.frame = NSRect(x: x, y: y, width: innerW, height: pickerH)
        y += pickerH + Self.sectionGap

        // Icon header: ICON on left, `< 1/3 > [Emoji]` on right.
        let emojiW: CGFloat = 58
        iconField.frame = NSRect(x: x + innerW - emojiW, y: y, width: emojiW, height: 24)
        iconNextButton.frame = NSRect(x: iconField.frame.minX - 6 - 24, y: y, width: 24, height: 24)
        iconPageLabel.frame = NSRect(x: iconNextButton.frame.minX - 28, y: y + 4, width: 28, height: 16)
        iconPrevButton.frame = NSRect(x: iconPageLabel.frame.minX - 24, y: y, width: 24, height: 24)
        iconCaption.frame = NSRect(x: x, y: y + 4, width: max(40, iconPrevButton.frame.minX - x - 8), height: 16)
        y += 24 + 5

        iconGrid.frame = NSRect(x: x, y: y, width: innerW, height: SpaceIconGridView.height)
        y += SpaceIconGridView.height + Self.sectionGap

        profileCaption.frame = NSRect(x: x, y: y, width: innerW, height: 16)
        y += 16 + 5
        let profileH = profileBar.height(forWidth: innerW)
        profileBar.frame = NSRect(x: x, y: y, width: innerW, height: profileH)
        y += profileH + 10

        if !errorLabel.isHidden {
            errorLabel.frame = NSRect(x: x, y: y, width: innerW, height: 18)
            y += 22
        }
        bodyView.frame = NSRect(x: 0, y: 0, width: scrollView.contentSize.width, height: y)

        // Footer bar pinned cleanly at the bottom.
        footerSeparator.frame = NSRect(x: face.minX + 12, y: footerTop, width: face.width - 24, height: 1)
        let btnY = footerTop + (Self.footerHeight - 34) / 2
        let save = saveButton.intrinsicContentSize, cancel = cancelButton.intrinsicContentSize
        saveButton.frame = NSRect(x: face.maxX - Self.innerPad - save.width, y: btnY, width: save.width, height: save.height)
        cancelButton.frame = NSRect(x: saveButton.frame.minX - 8 - cancel.width, y: btnY, width: cancel.width,
                                    height: cancel.height)
        if let deleteButton {
            let del = deleteButton.intrinsicContentSize
            deleteButton.frame = NSRect(x: face.minX + Self.innerPad - 8, y: btnY + 1, width: del.width, height: del.height)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let y = footerSeparator.frame.midY
        let line = CGMutablePath()
        ScribblePen.stroke(line, CGPoint(x: faceRect.minX + 12, y: y), CGPoint(x: faceRect.maxX - 12, y: y),
                           seed: AereTheme.seed(for: "aere.spaceEditorPopover.rule"), wobble: 0.25)
        ScribbleFlat.stroke(ctx, line, .rule, width: AereTheme.hairline, dark: dark)
    }
}

// MARK: - Profile switcher

/// Opened from the footer profile selector: switch profile (jumps to that profile's first Space), manage
/// profiles, or open an incognito window. `aere.profileSwitcher`.
final class ProfileSwitcherCard: OverlayCardView {
    let profileRow = ChipRowView(identifier: "aere.profileOptions", label: "Profiles")
    private(set) var newProfileButton: ScribbleNSButton!
    private(set) var manageButton: ScribbleNSButton!
    private(set) var incognitoButton: ScribbleNSButton!
    private let profiles: [(id: UUID, name: String)]
    var onSelectProfile: ((UUID) -> Void)?
    var onNewProfile: (() -> Void)?
    var onManage: (() -> Void)?
    var onIncognito: (() -> Void)?

    init(profiles: [(id: UUID, name: String)], currentProfileID: UUID?) {
        self.profiles = profiles
        super.init(identifier: "aere.profileSwitcher", title: "Profiles")
        profileRow.setChips(profiles.map { ($0.name, "aere.profileOption.\($0.name)", nil, nil) })
        profileRow.select(profiles.firstIndex { $0.id == currentProfileID })
        profileRow.onSelect = { [weak self] index in
            guard let self else { return }
            self.onSelectProfile?(self.profiles[index].id)
        }
        newProfileButton = .make("New Profile…", identifier: "aere.switcherNewProfileButton", target: self,
                                 action: #selector(newProfileClicked))
        manageButton = .make("Manage Profiles…", identifier: "aere.manageProfilesButton", target: self,
                             action: #selector(manageClicked))
        incognitoButton = .make("New Private Window", identifier: "aere.newIncognitoWindowButton", target: self,
                                action: #selector(incognitoClicked))
        [profileRow, newProfileButton, manageButton, incognitoButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func newProfileClicked() { onNewProfile?() }
    @objc private func manageClicked() { onManage?() }
    @objc private func incognitoClicked() { onIncognito?() }

    private let width: CGFloat = 300

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let inner = width - 2 * Self.padding - AereTheme.shadowOffset - 2
        let buttons = newProfileButton.intrinsicContentSize.height + 8 + manageButton.intrinsicContentSize.height + 8
            + incognitoButton.intrinsicContentSize.height
        let h = 16 + titleLabel.fittingSize.height + 14 + profileRow.height(forWidth: inner) + 14 + buttons
            + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        var y = r.minY
        let rowHeight = profileRow.height(forWidth: r.width)
        profileRow.frame = NSRect(x: r.minX, y: y, width: r.width, height: rowHeight)
        y += rowHeight + 14
        for button in [newProfileButton!, manageButton!, incognitoButton!] {
            let size = button.intrinsicContentSize
            button.frame = NSRect(x: r.minX, y: y, width: min(r.width, size.width), height: size.height)
            y += size.height + 8
        }
    }
}

// MARK: - Profiles manager

/// Create, rename and delete profiles. `aere.profilesManagerSheet`. Deleting asks at the button, because it removes the
/// profile's cookies and storage from disk.
final class ProfilesManagerCard: OverlayCardView, ErrorLabelCard {
    struct Row {
        let id: UUID
        let name: String
        let spaceCount: Int
        let canDelete: Bool

        /// What goes and what stays: see `Workspace.deleteProfile`. It names the big things and says it isn't all of them;
        /// chats stay in the agents' own history.
        var deleteQuestion: String {
            let spaces = switch spaceCount {
            case 0: "its tabs"
            case 1: "its Space with its tabs"
            default: "its \(spaceCount) Spaces with their tabs"
            }
            return "Delete the profile “\(name)”? Everything in it goes for good, including \(spaces), notes and Sketchbooks, "
                + "agent projects and artifacts, captures, history, passwords, extensions, web apps and website data. "
                + "Files you downloaded, project folders and your agents' own chat history stay."
        }
    }

    let nameBox = ScribbleFieldBox(identifier: "aere.profileNameInput", placeholder: "New profile name")
    let errorLabel = ScribbleLabels.body("", size: 11.5, swatch: .warningText)
    private let list = FlippedView()
    private let keyed = KeyedItemList(markIdentifier: "aere.profiles.focusMark")
    private(set) var addButton: ScribbleNSButton!
    private(set) var saveButton: ScribbleNSButton!
    private(set) var incognitoButton: ScribbleNSButton!
    private(set) var doneButton: ScribbleNSButton!
    private var rows: [Row] = []
    private var rowViews: [(view: KeyedItemView, label: NSTextField, detail: NSTextField, rename: ScribbleNSButton, delete: ScribbleNSButton?)] = []
    private var renamingID: UUID?
    /// What was typed for a new profile before Rename took the field: it comes back afterwards.
    private var draft = ""

    var onCreate: ((String) -> Void)?
    var onRename: ((UUID, String) -> Void)?
    var onDelete: ((UUID) -> Void)?
    var onIncognito: (() -> Void)?

    init(rows: [Row]) {
        super.init(identifier: "aere.profilesManagerSheet", title: "Profiles")
        nameBox.field.delegate = self
        ScribbleLabels.identify(errorLabel, "aere.profileManagerError")
        errorLabel.isHidden = true
        addButton = .make("Add Profile", identifier: "aere.newProfileButton", style: .primary, target: self,
                          action: #selector(addClicked))
        saveButton = .make("Rename", identifier: "aere.profileSaveButton", style: .primary, target: self,
                           action: #selector(saveClicked))
        saveButton.isHidden = true
        incognitoButton = .make("New Private Window", identifier: "aere.newIncognitoButton", target: self,
                                action: #selector(incognitoClicked))
        doneButton = .make("Done", identifier: "aere.profilesDoneButton", target: self, action: #selector(doneClicked))
        onSubmit = { [weak self] in
            guard let self else { return }
            if self.renamingID != nil { self.saveClicked() } else { self.addClicked() }
        }
        [list, nameBox, errorLabel, addButton, saveButton, incognitoButton, doneButton].forEach(addSubview)
        keyed.onEscape = { [weak self] in self?.onCancel?() }
        setRows(rows)
        focus(nameBox.field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// `keepsRename`: another profile changed, so a rename being typed goes on.
    func setRows(_ rows: [Row], keepsRename: Bool = false) {
        self.rows = rows
        keyed.update {
            makeRows()
            return rowViews.map(\.view)
        }
        if let id = renamingID, !keepsRename || !rows.contains(where: { $0.id == id }) {
            endRename()
            keyed.focus(id.uuidString)
        }
        needsLayout = true
    }

    /// (2026-12-16) What the form said ("… is already taken.") goes with the rename.
    private func endRename() {
        showError(nil)
        renamingID = nil
        nameBox.field.stringValue = draft
        draft = ""
        saveButton.isHidden = true
        addButton.isHidden = false
        needsLayout = true
    }

    private func makeRows() {
        list.subviews.forEach { $0.removeFromSuperview() }
        rowViews = rows.map { row in
            let view = KeyedItemView(itemID: row.id.uuidString)
            view.onRename = { [weak self] in self?.beginRename(row.id) }
            if row.canDelete { view.onDelete = { [weak self] in self?.askDelete(row.id) } }
            view.itemMenu = { [weak self] in
                ItemMenu(rename: .init("Rename…", "aere.menu.renameProfile") { self?.beginRename(row.id) },
                         delete: row.canDelete ? [.init("Delete…", "aere.menu.deleteProfile") { self?.askDelete(row.id) }] : [])
            }
            let label = ScribbleLabels.body(row.name, size: 14, swatch: .ink, weight: .semibold)
            ScribbleLabels.identify(label, "aere.profileRow.\(row.name)", label: row.name)
            label.setAccessibilityElement(true)
            let detail = ScribbleLabels.body(row.spaceCount == 1 ? "1 Space" : "\(row.spaceCount) Spaces", size: 11.5)
            let rename = ScribbleNSButton.make("Rename", identifier: "aere.renameProfileButton.\(row.name)", target: self,
                                               action: #selector(renameClicked(_:)))
            var delete: ScribbleNSButton?
            if row.canDelete {
                let button = ScribbleNSButton.make("Delete…", identifier: "aere.deleteProfileButton.\(row.name)", target: self,
                                                   action: #selector(deleteClicked(_:)))
                delete = button
            }
            [label, detail, rename].forEach(view.addSubview)
            if let delete { view.addSubview(delete) }
            list.addSubview(view)
            return (view, label, detail, rename, delete)
        }
    }

    @objc private func addClicked() { onCreate?(nameBox.field.stringValue) }

    @objc private func saveClicked() {
        guard let renamingID else { return }
        onRename?(renamingID, nameBox.field.stringValue)
    }

    private func id(of sender: NSView) -> UUID? { (sender.superview as? KeyedItemView).flatMap { UUID(uuidString: $0.itemID) } }

    @objc private func renameClicked(_ sender: NSButton) { id(of: sender).map(beginRename) }

    private func beginRename(_ id: UUID) {
        guard let row = rows.first(where: { $0.id == id }) else { return }
        if renamingID == nil { draft = nameBox.field.stringValue }
        showError(nil)
        renamingID = id
        nameBox.field.stringValue = row.name
        saveButton.isHidden = false
        addButton.isHidden = true
        needsLayout = true
        focus(nameBox.field)
    }

    /// Esc while a profile is renamed keeps its name, and the card.
    override func leaveForm() -> Bool {
        guard let id = renamingID else { return false }
        endRename()
        keyed.focus(id.uuidString)
        return true
    }

    @objc private func deleteClicked(_ sender: NSButton) { id(of: sender).map(askDelete) }

    private func askDelete(_ id: UUID) {
        guard let row = rows.first(where: { $0.id == id }), let button = rowViews.first(where: { $0.view.itemID == id.uuidString })?.delete else { return }
        showError(nil)
        ItemDeleteConfirm.ask(row.deleteQuestion, identifier: "aere.profileDeleteAsk", at: button) { [weak self] in
            guard let self, self.rows.contains(where: { $0.id == row.id }) else { return }
            self.onDelete?(row.id)
        }
    }

    @objc private func incognitoClicked() { onIncognito?() }
    @objc private func doneClicked() { onCancel?() }

    private let width: CGFloat = 400
    private let rowHeight: CGFloat = 40

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        var h = 16 + titleLabel.fittingSize.height + 14
        h += CGFloat(rows.count) * rowHeight + 12 + 38 + 10
        if !errorLabel.isHidden { h += 22 }
        h += 36 + 14 + 36 + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        var y = r.minY
        list.frame = NSRect(x: r.minX, y: y, width: r.width, height: CGFloat(rows.count) * rowHeight)
        for (index, view) in rowViews.enumerated() {
            view.view.frame = NSRect(x: 0, y: CGFloat(index) * rowHeight, width: r.width, height: rowHeight)
            let top: CGFloat = 0
            var right = r.width - 4
            if let delete = view.delete {
                let size = delete.intrinsicContentSize
                delete.frame = NSRect(x: right - size.width, y: top + 2, width: size.width, height: size.height)
                right = delete.frame.minX - 6
            }
            let renameSize = view.rename.intrinsicContentSize
            view.rename.frame = NSRect(x: right - renameSize.width, y: top + 2, width: renameSize.width,
                                       height: renameSize.height)
            let textWidth = view.rename.frame.minX - 8
            view.label.frame = NSRect(x: 8, y: top + 2, width: textWidth - 8, height: 18)
            view.detail.frame = NSRect(x: 8, y: top + 20, width: textWidth - 8, height: 16)
        }
        y += list.frame.height + 12
        let primary = addButton.isHidden ? saveButton! : addButton!
        let primarySize = primary.intrinsicContentSize
        nameBox.frame = NSRect(x: r.minX, y: y, width: r.width - primarySize.width - 8, height: 38)
        primary.frame = NSRect(x: r.maxX - primarySize.width, y: y + 2, width: primarySize.width, height: primarySize.height)
        y += 38 + 10
        if !errorLabel.isHidden {
            errorLabel.frame = NSRect(x: r.minX, y: y, width: r.width, height: 18)
            y += 22
        }
        let incognitoSize = incognitoButton.intrinsicContentSize
        incognitoButton.frame = NSRect(x: r.minX, y: y + 14, width: incognitoSize.width, height: incognitoSize.height)
        let doneSize = doneButton.intrinsicContentSize
        doneButton.frame = NSRect(x: r.maxX - doneSize.width, y: y + 14, width: doneSize.width, height: doneSize.height)
    }
}

// MARK: - Rename

/// One text field + Save (folders). `aere.renameCard`.
final class RenameCard: OverlayCardView, ErrorLabelCard {
    let nameBox: ScribbleFieldBox
    let errorLabel = ScribbleLabels.body("", size: 11.5, swatch: .warningText)
    private(set) var saveButton: ScribbleNSButton!
    var onSave: ((String) -> Void)?

    init(title: String, name: String) {
        nameBox = ScribbleFieldBox(identifier: "aere.renameInput", placeholder: "Name")
        super.init(identifier: "aere.renameCard", title: title)
        nameBox.field.stringValue = name
        nameBox.field.delegate = self
        errorLabel.isHidden = true
        saveButton = .make("Save", identifier: "aere.renameSaveButton", style: .primary, target: self,
                           action: #selector(saveClicked))
        onSubmit = { [weak self] in self?.saveClicked() }
        [nameBox, errorLabel, saveButton].forEach(addSubview)
        focus(nameBox.field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func saveClicked() { onSave?(nameBox.field.stringValue) }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let h = 16 + titleLabel.fittingSize.height + 14 + 38 + (errorLabel.isHidden ? 0 : 22) + Self.padding
            + AereTheme.shadowOffset + 2
        return NSSize(width: min(320, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        let save = saveButton.intrinsicContentSize
        nameBox.frame = NSRect(x: r.minX, y: r.minY, width: r.width - save.width - 8, height: 38)
        saveButton.frame = NSRect(x: r.maxX - save.width, y: r.minY + 2, width: save.width, height: save.height)
        errorLabel.frame = NSRect(x: r.minX, y: r.minY + 42, width: r.width, height: 18)
    }
}

// MARK: - New menu (+) and New Profile

/// (Separate profiles) What the sidebar's + offers: a new Space, or a new Profile. `aere.newMenuCard`; the items are
/// `aere.menu.newSpace` and `aere.menu.newProfile`. An in-window card rather than an `NSMenu`, so tests press the same
/// buttons a person does.
/// (2026-12-13) It also holds what left the sidebar footer: Archived Tabs, Downloads and Switch Profile….
final class NewMenuCard: OverlayCardView {
    private(set) var spaceButton: ScribbleNSButton!
    private(set) var profileButton: ScribbleNSButton!
    private(set) var sharedButton: ScribbleNSButton!
    /// (Project Spaces, Front door; Agents redesign PR 3) "New Project…".
    private(set) var projectButton: ScribbleNSButton!
    var onNewProject: (() -> Void)?
    /// (2026-12-13 footer redesign) What left the footer: Archived Tabs, Downloads (shown in the footer only while
    /// something downloads) and the profile switcher (the profile pill).
    private(set) var archiveButton: ScribbleNSButton!
    private(set) var downloadsButton: ScribbleNSButton!
    private(set) var switchProfileButton: ScribbleNSButton!
    var onNewSpace: (() -> Void)?
    var onNewProfile: (() -> Void)?
    /// (2026-12-10) "Open Shared Space…": add a Space from a file shared by Aere.
    var onOpenShared: (() -> Void)?
    var onShowArchive: (() -> Void)?
    var onShowDownloads: (() -> Void)?
    var onSwitchProfile: (() -> Void)?
    /// The rows top to bottom, in two groups with a line between them.
    private var groups: [[ScribbleNSButton]] = []
    private static let groupGap: CGFloat = 13

    init() {
        super.init(identifier: "aere.newMenuCard", title: "Spaces & More")
        spaceButton = .row("New Space", icon: .plus, identifier: "aere.menu.newSpace", target: self, action: #selector(spaceClicked))
        profileButton = .row("New Profile…", icon: .person, identifier: "aere.menu.newProfile", target: self,
                              action: #selector(profileClicked))
        sharedButton = .row("Open Shared Space…", icon: .link, identifier: "aere.menu.openSharedSpace", target: self,
                             action: #selector(sharedClicked))
        projectButton = .row("New Project…", icon: .folder, identifier: "aere.menu.newProject", target: self,
                              action: #selector(projectClicked))
        archiveButton = .row("Archived Tabs", icon: .archive, identifier: "aere.menu.archivedTabs", target: self,
                              action: #selector(archiveClicked))
        downloadsButton = .row("Downloads", icon: .download, identifier: "aere.menu.downloads", target: self,
                                action: #selector(downloadsClicked))
        switchProfileButton = .row("Switch Profile…", icon: .person, identifier: "aere.menu.switchProfile", target: self,
                                    action: #selector(switchProfileClicked))
        groups = [[spaceButton, projectButton, profileButton, sharedButton], [archiveButton, downloadsButton, switchProfileButton]]
        groups.joined().forEach(addSubview)
        showsTitle = false
        focus(self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // (#656) The + used to open the Space editor with one press: Return (or Enter) on the card still does, so the old
    // muscle memory costs one key. Esc closes the card (OverlayCardView.cancelOperation).
    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { onNewSpace?() } else { super.keyDown(with: event) }
    }

    @objc private func spaceClicked() { onNewSpace?() }
    @objc private func profileClicked() { onNewProfile?() }
    @objc private func sharedClicked() { onOpenShared?() }
    @objc private func projectClicked() { onNewProject?() }
    @objc private func archiveClicked() { onShowArchive?() }
    @objc private func downloadsClicked() { onShowDownloads?() }
    @objc private func switchProfileClicked() { onSwitchProfile?() }

    private static let width: CGFloat = 236
    private static let pad: CGFloat = 8

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let rows = CGFloat(groups.joined().count) * ScribbleNSButton.solidHeight
        return NSSize(width: min(Self.width, maxWidth), height: 2 * Self.pad + rows + Self.groupGap + AereTheme.shadowOffset + 2)
    }

    /// Where the line between the groups is.
    private var lineY: CGFloat { faceRect.minY + Self.pad + CGFloat(groups[0].count) * ScribbleNSButton.solidHeight + Self.groupGap / 2 }

    override func layout() {
        super.layout()
        let face = faceRect, x = face.minX + Self.pad + 9, width = face.width - 2 * Self.pad - 18
        ScribbleButtonRow.stack(groups[0], x: x, width: width, top: face.minY + Self.pad)
        ScribbleButtonRow.stack(groups[1], x: x, width: width, top: lineY + Self.groupGap / 2)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let line = CGMutablePath()
        ScribblePen.stroke(line, CGPoint(x: faceRect.minX + 17, y: lineY), CGPoint(x: faceRect.maxX - 17, y: lineY),
                           seed: AereTheme.seed(for: "aere.newMenuCard.line"), wobble: 0.3)
        ScribbleFlat.stroke(ctx, line, .rule, width: AereTheme.hairline, dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }
}

/// (Separate profiles) Names a new profile. It shares nothing with the others: its own cookies and website data,
/// history, passwords, addresses, Easels, Notes, archive, extensions. `aere.newProfileCard`.
final class NewProfileCard: OverlayCardView, ErrorLabelCard {
    let nameBox = ScribbleFieldBox(identifier: "aere.newProfileNameInput", placeholder: "Profile name")
    let errorLabel = ScribbleLabels.body("", size: 11.5, swatch: .warningText)
    private let note = ScribbleLabels.body("Shares nothing with your other profiles.",
                                           size: 11.5)
    private(set) var createButton: ScribbleNSButton!
    private(set) var cancelButton: ScribbleNSButton!
    var onCreate: ((String) -> Void)?

    init() {
        super.init(identifier: "aere.newProfileCard", title: "New Profile")
        nameBox.field.delegate = self
        ScribbleLabels.identify(errorLabel, "aere.newProfileError")
        errorLabel.isHidden = true
        ScribbleLabels.identify(note, "aere.newProfileNote")
        note.lineBreakMode = .byWordWrapping
        note.maximumNumberOfLines = 3
        createButton = .make("Create", identifier: "aere.newProfileCreateButton", style: .primary, target: self,
                             action: #selector(createClicked))
        cancelButton = .make("Cancel", identifier: "aere.newProfileCancelButton", target: self, action: #selector(cancelClicked))
        onSubmit = { [weak self] in self?.createClicked() }
        [nameBox, note, errorLabel, createButton, cancelButton].forEach(addSubview)
        focus(nameBox.field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func createClicked() { onCreate?(nameBox.field.stringValue) }
    @objc private func cancelClicked() { onCancel?() }

    private let width: CGFloat = 340

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        var h: CGFloat = 16 + titleLabel.fittingSize.height + 14 + 38 + 10 + 16 + 8
        if !errorLabel.isHidden { h += 22 }
        h += 36 + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        var y = r.minY
        nameBox.frame = NSRect(x: r.minX, y: y, width: r.width, height: 38)
        y += 38 + 10
        note.frame = NSRect(x: r.minX, y: y, width: r.width, height: 16)
        y += 16 + 8
        if !errorLabel.isHidden {
            errorLabel.frame = NSRect(x: r.minX, y: y, width: r.width, height: 18)
            y += 22
        }
        let create = createButton.intrinsicContentSize, cancel = cancelButton.intrinsicContentSize
        createButton.frame = NSRect(x: r.maxX - create.width, y: y, width: create.width, height: create.height)
        cancelButton.frame = NSRect(x: createButton.frame.minX - 8 - cancel.width, y: y, width: cancel.width,
                                    height: cancel.height)
    }
}

/// (Playtest 2026-12-12) "Delete <Space>?" — Delete Space (the Space dot's menu, the Space editor) asks first when the
/// Space holds anything, since its tabs, pinned tabs, folders, notes and Sketchbooks go with it for good; an empty Space
/// is deleted at once. `aere.spaceDeleteCard`; buttons `aere.spaceDeleteConfirm`
/// / `aere.spaceDeleteCancel`.
final class SpaceDeleteCard: OverlayCardView {
    private let message: NSTextField
    private(set) var deleteButton: ScribbleNSButton!
    private(set) var cancelButton: ScribbleNSButton!
    var onDelete: (() -> Void)?

    /// `isSynced`: the person's other Macs lose it too, with what only they have in it.
    init(name: String, isEmpty: Bool, isSynced: Bool) {
        let what = isEmpty ? "“\(name)” is empty\(isSynced ? " on this Mac" : ""). It goes with its colour and settings"
            : "“\(name)” and everything in it (its tabs, pinned tabs, folders, notes and Sketchbooks) will be deleted"
        message = ScribbleLabels.body("\(what)\(isSynced ? ", here and on your other Macs" : ""). This can’t be undone.", size: 12.5)
        message.maximumNumberOfLines = 5
        message.lineBreakMode = .byWordWrapping
        super.init(identifier: "aere.spaceDeleteCard", title: "Delete Space?")
        deleteButton = .make("Delete", identifier: "aere.spaceDeleteConfirm", style: .primary, target: self,
                             action: #selector(deleteClicked))
        cancelButton = .make("Cancel", identifier: "aere.spaceDeleteCancel", target: self, action: #selector(cancelClicked))
        [message, deleteButton, cancelButton].forEach(addSubview)
        focus(self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var acceptsFirstResponder: Bool { true }

    @objc private func deleteClicked() { onDelete?() }
    @objc private func cancelClicked() { onCancel?() }

    private let width: CGFloat = 340

    private var messageHeight: CGFloat {
        let textWidth = width - 2 * Self.padding - AereTheme.shadowOffset - 2
        return ceil(message.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: textWidth, height: 200)).height ?? 32)
    }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let h = 16 + titleLabel.fittingSize.height + 14 + messageHeight + 16 + 34 + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        message.frame = NSRect(x: r.minX, y: r.minY, width: r.width, height: messageHeight)
        let y = message.frame.maxY + 16
        let delete = deleteButton.intrinsicContentSize.width + 12, cancel = cancelButton.intrinsicContentSize.width + 12
        deleteButton.frame = NSRect(x: r.maxX - delete, y: y, width: delete, height: 34)
        cancelButton.frame = NSRect(x: deleteButton.frame.minX - 10 - cancel, y: y, width: cancel, height: 34)
    }
}
