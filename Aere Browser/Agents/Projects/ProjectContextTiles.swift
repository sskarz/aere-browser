//
//  ProjectContextTiles.swift
//  Aere Browser
//
//  (Context tab redesign, 2026-12-26) What the Context tab is drawn with: the instructions' sheet, a picture for each tool and
//  skill, and a line for each folder and note.
//

import AereAgentKit
import AppKit
import Foundation
import SwiftUI

/// Hovers, and opens with a click or VoiceOver's press.
class ProjectContextItemView: KeyedItemView {
    private(set) var isHovering = false { didSet { if isHovering != oldValue { hoverChanged() } } }
    private var area: NSTrackingArea?

    func hoverChanged() { needsDisplay = true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard area == nil else { return }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        self.area = area
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    /// (A click opens it; the second of a double-click does nothing more.)
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }

    override func mouseUp(with event: NSEvent) {
        guard event.clickCount == 1, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onOpen?()
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onOpen else { return false }
        onOpen()
        return true
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

// MARK: - Instructions

/// The person's words for every chat: a sheet that looks out of its box, and comes up a little under the pointer.
final class ProjectInstructionsSheetView: ProjectContextItemView {
    static let height: CGFloat = 142
    private let sheet = Sheet()
    private(set) var text = ""

    init() {
        super.init(itemID: "instructions", kind: "instructions")
        ScribbleLabels.identify(self, "aere.context.instructions", label: "Instructions")
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        clipsToBounds = true
        addSubview(sheet)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ text: String, isReadOnly: Bool, onOpen openAction: (() -> Void)? = nil, onDelete deleteAction: (() -> Void)? = nil) {
        self.text = text
        sheet.show(text)
        setAccessibilityValue(text)
        itemMenu = { [weak self] in
            var menu = ItemMenu()
            if let open = openAction ?? self?.onOpen {
                menu.open = [.init("Open Project Settings\u{2026}", "aere.context.instructions.menu.open", open)]
            }
            if !text.isEmpty, !isReadOnly {
                if let deleteAction {
                    menu.delete = [.init("Delete Instructions", "aere.context.instructions.menu.delete", deleteAction)]
                } else {
                    menu.delete = [.init("Delete Instructions", "aere.context.instructions.menu.delete") { [weak self] in self?.onDelete?() }]
                }
            }
            return menu
        }
    }

    override func keyDown(with event: NSEvent) {
        // (⌫ with nothing written: there is nothing to take away.)
        if text.isEmpty, [51, 117].contains(event.keyCode) { return }
        super.keyDown(with: event)
    }

    private var sheetFrame: NSRect { NSRect(x: 26, y: isHovering ? 14 : 20, width: bounds.width - 52, height: bounds.height) }

    override func hoverChanged() {
        guard window != nil, !AereTheme.reduceMotion else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            sheet.animator().setFrameOrigin(sheetFrame.origin)
        }
    }

    override func layout() {
        super.layout()
        sheet.frame = sheetFrame
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ScribbleFlat.fill(ctx, CGPath(roundedRect: bounds, cornerWidth: 14, cornerHeight: 14, transform: nil), .field,
                          dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }

    private final class Sheet: FlippedDrawnView {
        private let title = NSTextField(labelWithString: "Instructions")
        private let words = ScribbleLabels.body("", size: 13)

        init() {
            super.init(frame: .zero)
            title.font = AereTheme.nsTitleFont(size: 19, weight: .bold)
            title.textColor = AereTheme.Swatch.ink.nsColor
            words.lineBreakMode = .byWordWrapping
            words.maximumNumberOfLines = 4
            words.cell?.wraps = true
            for label in [title, words] {
                label.setAccessibilityElement(false)
                addSubview(label)
            }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func show(_ text: String) {
            if text.isEmpty {
                words.stringValue = "What every chat here should know"
                words.textColor = AereTheme.Swatch.inkFaint.nsColor
            } else {
                words.allowsEditingTextAttributes = true
                words.attributedStringValue = AgentPaneMarkdownStyle.attributed(text, fontSize: 13, color: .inkSecondary)
            }
        }

        override func layout() {
            super.layout()
            let height = ceil(title.fittingSize.height)
            title.frame = NSRect(x: 20, y: 14, width: bounds.width - 40, height: height)
            words.frame = NSRect(x: 20, y: 24 + height, width: bounds.width - 40, height: 70)
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            let dark = AereTheme.Swatch.isDark(effectiveAppearance), seed = AereTheme.seed(for: "aere.context.instructions")
            ScribbleCardPainter.drawCard(ctx, rect: bounds.insetBy(dx: 1.5, dy: 1.5), seed: seed, dark: dark, radius: 10, offset: 0, face: .card,
                                         lineWidth: ScribbleFlat.line, wobble: 0.4)
            ScribbleCardPainter.drawUnderline(ctx, under: title.frame, textWidth: title.attributedStringValue.size().width, seed: seed, dark: dark)
        }
    }
}

// MARK: - Tiles

/// A tool or a skill of the project as a picture with its name, or the Marketplace.
final class ProjectContextTileView: ProjectContextItemView {
    static let height: CGFloat = 104
    /// With the logos of the agents that have it.
    static let agentHeight: CGFloat = 124
    var key: String { "\(itemKind):\(itemID)" }
    private let picture = ProjectItemPictureView(.glyph(.puzzle))
    private let label = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .medium)
    private let isMarket: Bool
    private var logos: [AgentBrandLogoView] = []
    /// "Off here"
    let offLabel = ScribbleLabels.body("", size: 11.5, weight: .medium)

    init(itemID: String, kind: String, isMarket: Bool = false) {
        self.isMarket = isMarket
        super.init(itemID: itemID, kind: kind)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityElement(false)
        picture.isHidden = isMarket
        offLabel.setAccessibilityElement(false)
        offLabel.isHidden = true
        [picture, label, offLabel].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// ← and → too: they stand beside each other.
    override func keyDown(with event: NSEvent) {
        guard window?.firstResponder === self, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
              [123, 124].contains(event.keyCode) else { return super.keyDown(with: event) }
        list?.move(from: self, by: event.keyCode == 124 ? 1 : -1)
    }

    static func market() -> ProjectContextTileView {
        let tile = ProjectContextTileView(itemID: "marketplace", kind: "marketplace", isMarket: true)
        ScribbleLabels.identify(tile, "aere.context.marketplace", label: "Marketplace")
        tile.label.stringValue = "Marketplace"
        tile.label.font = AereTheme.nsBodyFont(size: 13, weight: .semibold)
        return tile
    }

    /// `row`: its row in the settings, which knows all it does. `solve`: opens the place that says what it needs.
    func show(_ row: ProjectKitItemView, at index: Int, solve: @escaping () -> Void) {
        let name = row.accessibilityLabel() ?? ""
        ScribbleLabels.identify(self, "aere.context.tile.\(index)", label: name)
        label.stringValue = name
        label.textColor = (row.isOn ? AereTheme.Swatch.ink : .inkSecondary).nsColor
        picture.face = row.face
        picture.isDim = !row.isOn
        picture.needsYou = row.hasProblem && !row.isReadOnly
        setAccessibilityValue(row.accessibilityValue() as? String)
        toolTip = row.hasProblem ? row.toolTip : name
        itemMenu = row.itemMenu
        onOpen = row.hasProblem && !row.isReadOnly ? solve : row.onOpen
        onDelete = row.onDelete
    }

    /// Something the person's agents have for every chat, with their logos.
    func show(_ item: ProjectAgentItem, off: [String: AgentChatLeftOut], at index: Int, open: @escaping () -> Void) {
        let isGone = item.isGone(off)
        ScribbleLabels.identify(self, "aere.context.agentTile.\(index)", label: item.name)
        label.stringValue = item.name
        label.textColor = (isGone ? AereTheme.Swatch.inkSecondary : .ink).nsColor
        picture.face = item.picture
        picture.isDim = isGone
        picture.needsYou = false
        offLabel.stringValue = isGone ? "Off here" : ""
        offLabel.isHidden = !isGone
        let without = Set(item.agents.filter { !item.isOn(for: $0, off) })
        updateAgentLogos(item.agents, without: without, isGone: isGone)
        setAccessibilityValue(ProjectAgentItemWords.line(item, off))
        toolTip = item.name
        onOpen = open
        needsLayout = true
    }

    /// A plugin, tool, or skill hosted on another Mac (same tile geometry, dimming, and needs-you dot as local).
    func showRemotePart(name: String, face: ProjectItemPictureView.Face, isOn: Bool, hasProblem: Bool, isReadOnly: Bool,
                        detail: String, at index: Int, open: @escaping () -> Void) {
        ScribbleLabels.identify(self, "aere.remote.context.tile.\(index)", label: name)
        label.stringValue = name
        label.textColor = (isOn ? AereTheme.Swatch.ink : .inkSecondary).nsColor
        picture.face = face
        picture.isDim = !isOn
        picture.needsYou = hasProblem && !isReadOnly
        offLabel.stringValue = ""
        offLabel.isHidden = true
        updateAgentLogos([], without: [], isGone: false)
        setAccessibilityValue(detail)
        toolTip = hasProblem && !detail.isEmpty ? detail : name
        onOpen = open
        needsLayout = true
    }

    /// Something the remote Mac's agents have for every chat, with their logos and per-agent dim state.
    func showRemoteAgentItem(name: String, face: ProjectItemPictureView.Face, agents: [AgentPaneAgentKind],
                             without: Set<AgentPaneAgentKind>, isGone: Bool, detail: String, at index: Int, open: @escaping () -> Void) {
        ScribbleLabels.identify(self, "aere.remote.context.agentTile.\(index)", label: name)
        label.stringValue = name
        label.textColor = (isGone ? AereTheme.Swatch.inkSecondary : .ink).nsColor
        picture.face = face
        picture.isDim = isGone
        picture.needsYou = false
        offLabel.stringValue = isGone ? "Off here" : ""
        offLabel.isHidden = !isGone
        updateAgentLogos(agents, without: without, isGone: isGone)
        setAccessibilityValue(detail)
        toolTip = name
        onOpen = open
        needsLayout = true
    }

    private func updateAgentLogos(_ kinds: [AgentPaneAgentKind], without: Set<AgentPaneAgentKind>, isGone: Bool) {
        if logos.count != kinds.count || !zip(logos, kinds).allSatisfy({ $0.logo == AereAgent(kind: $1).logo }) {
            logos.forEach { $0.removeFromSuperview() }
            logos = kinds.map { AgentBrandLogoView(logo: AereAgent(kind: $0).logo, size: 14) }
            logos.forEach(addSubview)
        }
        // (Some of its agents go without it: only their logos are dim.)
        for (logo, kind) in zip(logos, kinds) { logo.alphaValue = !isGone && without.contains(kind) ? ScribbleFlat.dimmed : 1 }
    }

    override func layout() {
        super.layout()
        picture.place(NSRect(x: ((bounds.width - 50) / 2).rounded(), y: 10, width: 50, height: 50))
        label.frame = NSRect(x: 2, y: 69, width: bounds.width - 4, height: 18)
        guard !logos.isEmpty else { return }
        let words = offLabel.isHidden ? 0 : ceil(offLabel.attributedStringValue.size().width) + 4, gap: CGFloat = 4
        let all = CGFloat(logos.count) * (14 + gap) - gap + (words == 0 ? 0 : words + gap)
        // (No room for both: that it is off counts more.)
        let fits = all <= bounds.width
        var x = max(0, ((bounds.width - (fits ? all : words)) / 2).rounded())
        for logo in logos {
            logo.isHidden = !fits
            guard fits else { continue }
            logo.frame = NSRect(x: x, y: 92, width: 14, height: 14)
            x += 14 + gap
        }
        offLabel.frame = NSRect(x: x, y: 91, width: words, height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if isHovering {
            ScribbleFlat.fill(ctx, CGPath(roundedRect: bounds.insetBy(dx: 2, dy: 1), cornerWidth: 12, cornerHeight: 12, transform: nil), .hover, dark: dark)
        }
        guard isMarket else { return }
        let tile = NSRect(x: ((bounds.width - 50) / 2).rounded(), y: 10, width: 50, height: 50)
        ScribbleCardPainter.drawCard(ctx, rect: tile.insetBy(dx: 1, dy: 1), seed: AereTheme.seed(for: "aere.context.marketplace"), dark: dark, radius: 12, offset: 3,
                                     face: .card, lineWidth: ScribbleFlat.line, wobble: 0.3)
        ScribbleFlat.stroke(ctx, ScribbleGlyph.store.path(in: tile.insetBy(dx: 9, dy: 9), seed: 5), .ink, width: 1.7, dark: dark)
    }
}

// MARK: - The list

/// A folder or a note of the project: its name, what it is, and when it last changed.
final class ProjectContextListRowView: ProjectContextItemView {
    struct Item {
        var name: String
        var what: String
        var glyph: ScribbleGlyph
        var changed: Date?
        var hasProblem = false
        /// Whether the row has an options menu to expose via its `···` button.
        var showsOptions = true
        /// Its row in the settings, which knows all it does.
        var row: KeyedItemView
    }

    static let height: CGFloat = 58
    var key: String { "\(itemKind):\(itemID)" }
    private let nameLabel = ScribbleLabels.body("", size: 15, swatch: .ink, weight: .medium)
    private let whatLabel = ScribbleLabels.body("", size: 13)
    let whenLabel = ScribbleLabels.body("", size: 13)
    let moreButton: ScribbleIconButton
    private var glyph = ScribbleGlyph.folder
    private var changed: Date?
    private var what = ""
    private weak var row: KeyedItemView?

    override init(itemID: String, kind: String) {
        moreButton = ScribbleIconButton(glyph: .more, identifier: "aere.context.list.more", label: "Options")
        super.init(itemID: itemID, kind: kind)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        whatLabel.lineBreakMode = .byTruncatingTail
        whenLabel.alignment = .right
        moreButton.target = self
        moreButton.action = #selector(morePressed)
        moreButton.glyphColor = .inkSecondary
        for label in [nameLabel, whatLabel, whenLabel] { label.setAccessibilityElement(false) }
        let parts: [NSView] = [nameLabel, whatLabel, whenLabel, moreButton]
        parts.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ item: Item, at index: Int) {
        ScribbleLabels.identify(self, "aere.context.list.\(index)", label: item.name)
        ScribbleLabels.identify(moreButton, "aere.context.list.\(index).more", label: "Options for \(item.name)")
        nameLabel.stringValue = item.name
        whatLabel.stringValue = item.what
        whatLabel.textColor = (item.hasProblem ? AereTheme.Swatch.warningText : .inkSecondary).nsColor
        changed = item.changed
        what = item.what
        glyph = item.glyph
        (item.row as? ProjectMemoryRowView)?.standIn = self
        showTime()
        row = item.row
        moreButton.isHidden = !item.showsOptions
        toolTip = item.row.toolTip
        itemMenu = item.row.itemMenu
        onOpen = item.row.onOpen
        onDelete = item.row.onDelete
        onRename = item.row.onRename
        needsLayout = true
        needsDisplay = true
    }

    /// What the row in the settings offers VoiceOver. (Asked for only then: a note's menu reads its versions on disk.)
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? { row?.accessibilityCustomActions() }

    /// It goes on while the tab is open.
    func showTime() {
        whenLabel.stringValue = changed.map { Self.when($0) } ?? ""
        needsLayout = true // "9m ago" to "10m ago" needs more room.
        setAccessibilityValue([what, whenLabel.stringValue].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    /// "Now", "44m ago", "3h ago", "Dec 20".
    nonisolated static func when(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "Now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m ago" }
        if seconds < 86_400 { return "\(Int(seconds / 3600))h ago" }
        let isThisYear = Calendar.current.isDate(date, equalTo: now, toGranularity: .year)
        return date.formatted(isThisYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
    }

    @objc private func morePressed() {
        itemMenu?().build()?.popUp(positioning: nil, at: NSPoint(x: moreButton.frame.minX, y: moreButton.frame.maxY + 2), in: self)
    }

    override func layout() {
        super.layout()
        let right = bounds.width - 8
        let moreRoom: CGFloat
        if moreButton.isHidden {
            moreRoom = 0
        } else {
            moreButton.frame = NSRect(x: right - 26, y: (bounds.height - 26) / 2, width: 26, height: 26)
            moreRoom = 26 + 6
        }
        let when = whenLabel.stringValue.isEmpty ? 0 : ceil(whenLabel.attributedStringValue.size().width) + 4
        whenLabel.frame = NSRect(x: right - moreRoom - when, y: (bounds.height - 18) / 2, width: when, height: 18)
        let width = max(0, whenLabel.frame.minX - 52)
        nameLabel.frame = NSRect(x: 44, y: 9, width: width, height: 21)
        whatLabel.frame = NSRect(x: 44, y: 30, width: width, height: 18)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if isHovering {
            ScribbleFlat.fill(ctx, CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerWidth: 10, cornerHeight: 10, transform: nil), .hover, dark: dark)
        }
        ctx.setFillColor(AereTheme.Swatch.rule.cgColor(dark: dark))
        ctx.fill(CGRect(x: 8, y: 0, width: bounds.width - 16, height: 1))
        ScribbleFlat.stroke(ctx, glyph.path(in: CGRect(x: 8, y: bounds.midY - 13, width: 26, height: 26), seed: AereTheme.seed(for: itemID)), .ink, width: 1.4, dark: dark)
    }
}
