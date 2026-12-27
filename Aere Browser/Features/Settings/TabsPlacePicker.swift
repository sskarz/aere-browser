//
//  TabsPlacePicker.swift
//  Aere Browser
//
//  (Tabs on top, docs/features/tabs-on-top.md) Where the tabs are: small pictures of a window to pick from, in Settings and,
//  larger, in the first run.
//

import AppKit

final class TabsPlacePicker: NSView {
    let buttons: [TabsPlaceButton]
    var onPick: ((TabsPlace) -> Void)?
    private let gap: CGFloat

    var place: TabsPlace? {
        didSet {
            guard place != oldValue else { return }
            for button in buttons { button.isChosen = button.place == place }
        }
    }
    var isEnabled = true { didSet { buttons.forEach { $0.isEnabled = isEnabled } } }

    init(identifier: String, places: [TabsPlace] = TabsPlace.allCases, scale: CGFloat = 1) {
        gap = 8 * scale
        buttons = places.map { TabsPlaceButton($0, identifier: "\(identifier).\($0.rawValue)", scale: scale) }
        super.init(frame: .zero)
        for button in buttons {
            button.target = self
            button.action = #selector(pressed(_:))
            button.onArrow = { [weak self] in self?.step($0, from: button.place) }
            addSubview(button)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel("Tabs")
        setFrameSize(intrinsicContentSize)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
        let size = buttons.first?.intrinsicContentSize ?? .zero
        return NSSize(width: CGFloat(buttons.count) * (size.width + gap) - gap, height: size.height)
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 0
        for button in buttons {
            button.frame = NSRect(origin: NSPoint(x: x, y: 0), size: button.intrinsicContentSize)
            x += button.frame.width + gap
        }
    }

    @objc private func pressed(_ sender: TabsPlaceButton) {
        guard sender.place != place else { return }
        place = sender.place
        onPick?(sender.place)
    }

    /// ← and → pick the one beside.
    private func step(_ way: Int, from place: TabsPlace) {
        guard let index = buttons.firstIndex(where: { $0.place == place }), buttons.indices.contains(index + way) else { return }
        let next = buttons[index + way]
        window?.makeFirstResponder(next)
        next.performClick(nil)
    }
}

/// One of the pictures.
final class TabsPlaceButton: ScribbleDrawnButton {
    let place: TabsPlace
    var isChosen = false { didSet { if isChosen != oldValue { needsDisplay = true } } }
    fileprivate var onArrow: ((Int) -> Void)?
    private let scale: CGFloat
    private static let size = NSSize(width: 86, height: 74)

    init(_ place: TabsPlace, identifier: String, scale: CGFloat) {
        (self.place, self.scale) = (place, scale)
        super.init(frame: .zero)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .none
        ScribbleLabels.identify(self, identifier, label: place.menuName)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var intrinsicContentSize: NSSize { NSSize(width: Self.size.width * scale, height: Self.size.height * scale) }
    override func accessibilityRole() -> NSAccessibility.Role? { .radioButton }
    override func accessibilityValue() -> Any? { isChosen ? "on" : "off" }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: onArrow?(-1)
        case 124: onArrow?(1)
        default: super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.saveGState()
        ctx.scaleBy(x: scale, y: scale)
        let edge = CGPath(roundedRect: CGRect(origin: .zero, size: Self.size).insetBy(dx: 1.2, dy: 1.2), cornerWidth: 10, cornerHeight: 10, transform: nil)
        if isChosen {
            ScribbleFlat.stroke(ctx, edge, .accent, width: showsKeyboardFocus ? ScribbleFlat.focusLine : 1.6, dark: dark)
        } else if showsKeyboardFocus {
            ScribbleFlat.stroke(ctx, edge, .inkSecondary, width: 1.6, dark: dark)
        }
        let window = CGRect(x: 4, y: 5, width: 78, height: 46)
        ScribbleFlat.fill(ctx, CGPath(roundedRect: window, cornerWidth: 6, cornerHeight: 6, transform: nil), .pictureCoral, dark: dark)
        let page = switch place {
        case .left: CGRect(x: window.minX + 25, y: window.minY + 4, width: 49, height: 38)
        case .right: CGRect(x: window.minX + 4, y: window.minY + 4, width: 49, height: 38)
        case .top: CGRect(x: window.minX + 4, y: window.minY + 14, width: 70, height: 28)
        }
        ScribbleFlat.fill(ctx, CGPath(roundedRect: page, cornerWidth: 4, cornerHeight: 4, transform: nil), .settingsCard, dark: dark)
        let lines = CGMutablePath()
        for index in 0..<3 {
            let start = switch place {
            case .left: CGPoint(x: window.minX + 6, y: window.minY + 11 + CGFloat(index) * 8)
            case .right: CGPoint(x: window.minX + 58, y: window.minY + 11 + CGFloat(index) * 8)
            case .top: CGPoint(x: window.minX + 9 + CGFloat(index) * 21, y: window.minY + 8)
            }
            lines.addLines(between: [start, CGPoint(x: start.x + (place == .top ? 15 : 13), y: start.y)])
        }
        ScribbleFlat.stroke(ctx, lines, .ink, width: 2, dark: dark)
        ctx.restoreGState()
        let text = place.name as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: AereTheme.nsBodyFont(size: 12 * max(1, scale * 0.55), weight: isChosen ? .bold : .medium),
                                                         .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark)]
        let size = text.size(withAttributes: attributes)
        text.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: 62 * scale - size.height / 2), withAttributes: attributes)
    }
}
