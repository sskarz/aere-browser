//
//  AirTrafficCard.swift
//  Aere Browser
//
//  The Air Traffic Control editor (M6): an in-window overlay card with the add-rule form (pattern, match
//  kind, target), the ordered rule list (enable toggle, move up, delete) and the fallback for links no rule
//  matches. It edits `Workspace.airTraffic` directly; an invalid regular expression shows the warning banner
//  and adds nothing. (M15b) A switch under the fallback also routes links clicked inside Aere
//  (`aere.atcInAppLinksToggle`, off by default).
//

import AppKit
import Foundation

/// One rule in the list: "Host  docs.example.com  → Work", with a toggle, ↑ and ✕.
final class ATCRuleRowView: FlippedView {
    let toggle: ScribbleToggle
    let moveUpButton: ScribbleIconButton
    let deleteButton: ScribbleIconButton
    private let patternLabel: NSTextField
    private let detailLabel: NSTextField

    static let height: CGFloat = 40

    init(index: Int, rule: ATCRuleRecord, targetName: String, isTargetMissing: Bool) {
        toggle = ScribbleToggle(identifier: "aere.atcRuleToggle.\(index)", label: "Enabled", isOn: rule.isEnabled)
        moveUpButton = ScribbleIconButton(glyph: .chevronUp, identifier: "aere.atcRuleMoveUp.\(index)", label: "Move Up")
        deleteButton = ScribbleIconButton(glyph: .close, identifier: "aere.atcRuleDelete.\(index)", label: "Delete Rule")
        patternLabel = ScribbleLabels.body(rule.pattern, size: 13, swatch: rule.isEnabled ? .ink : .inkSecondary,
                                           weight: .medium)
        let detail = "\(rule.kind.label) → \(targetName)\(isTargetMissing ? " (Space deleted)" : "")"
        detailLabel = ScribbleLabels.body(detail, size: 11, swatch: isTargetMissing ? .warningText : .inkSecondary)
        super.init(frame: .zero)
        patternLabel.lineBreakMode = .byTruncatingMiddle
        [toggle, patternLabel, detailLabel, moveUpButton, deleteButton].forEach(addSubview)
        ScribbleLabels.identify(self, "aere.atcRuleRow.\(index)", label: "\(rule.pattern) \(detail)")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityValue(rule.isEnabled ? "on" : "off")
        moveUpButton.isEnabled = index > 0
        deleteButton.removesAtOnce = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        toggle.frame = NSRect(x: 0, y: 8, width: 24, height: 24)
        deleteButton.frame = NSRect(x: bounds.width - 28, y: 6, width: 28, height: 28)
        moveUpButton.frame = NSRect(x: deleteButton.frame.minX - 30, y: 6, width: 28, height: 28)
        let x: CGFloat = 32
        let width = moveUpButton.frame.minX - 6 - x
        patternLabel.frame = NSRect(x: x, y: 3, width: width, height: patternLabel.fittingSize.height)
        detailLabel.frame = NSRect(x: x, y: patternLabel.frame.maxY, width: width, height: detailLabel.fittingSize.height)
    }
}

final class AirTrafficCard: OverlayCardView {
    let atc: AirTrafficControl
    /// Spaces a rule can target, in sidebar order.
    var spacesProvider: () -> [(id: UUID, name: String)] = { [] }

    let patternBox = ScribbleFieldBox(identifier: "aere.atcPatternInput", placeholder: "Host, address prefix or regex")
    let kindPicker = ScribbleMenuButton(identifier: "aere.atcMatchKindPicker", title: "Host ▾")
    let targetPicker = ScribbleMenuButton(identifier: "aere.atcTargetPicker", title: "→ Paper Plane ▾")
    private(set) var addButton: ScribbleNSButton!
    let errorBanner = ScribbleBanner(identifier: "aere.atcErrorBanner")
    private let rulesCaption = ScribbleLabels.body("Rules — the first match wins", size: 11, weight: .semibold)
    private let emptyLabel = ScribbleLabels.body("No rules yet: every link opens in the fallback.", size: 12)
    private let list = FlippedView()
    /// (M7) The rule list scrolls inside the card (it used to grow the card past the window, cutting off the
    /// fallback picker), and at most `maxVisibleRows` rows are built, so 10 000 rules open instantly.
    private let listScroll = NSScrollView()
    private let moreLabel = ScribbleLabels.body("", size: 11, swatch: .inkSecondary)
    static let maxVisibleRows = 200
    static let visibleListRows = 6
    private(set) var rows: [ATCRuleRowView] = []
    private let fallbackCaption = ScribbleLabels.body("Other links open in", size: 12, swatch: .ink, weight: .medium)
    let fallbackPicker = ScribbleMenuButton(identifier: "aere.atcFallbackPicker", title: "Paper Plane ▾")
    /// (M15b) "Also route links clicked inside Aere".
    let inAppLinksToggle: ScribbleToggle
    private let inAppLinksLabel = ScribbleLabels.body("Also route links clicked inside Aere (new-tab links to another site)",
                                                      size: 12, swatch: .ink, weight: .medium)

    private(set) var kind: ATCMatchKind = .host
    /// nil = Little Arc.
    private(set) var targetSpaceID: UUID?

    init(atc: AirTrafficControl, spacesProvider: @escaping () -> [(id: UUID, name: String)]) {
        self.atc = atc
        self.spacesProvider = spacesProvider
        inAppLinksToggle = ScribbleToggle(identifier: "aere.atcInAppLinksToggle", label: "Route Links Clicked Inside Aere",
                                          isOn: atc.routesInAppLinks)
        super.init(identifier: "aere.atcRulesCard", title: "Flight Paths")
        inAppLinksToggle.target = self
        inAppLinksToggle.action = #selector(inAppLinksToggled(_:))
        inAppLinksLabel.maximumNumberOfLines = 2
        inAppLinksLabel.lineBreakMode = .byWordWrapping
        addButton = .make("Add Rule", identifier: "aere.atcAddButton", style: .primary, target: self,
                          action: #selector(addClicked))
        patternBox.field.delegate = self
        onSubmit = { [weak self] in self?.addRule() }
        kindPicker.menuProvider = { [weak self] in self?.kindMenu() ?? NSMenu() }
        targetPicker.menuProvider = { [weak self] in self?.spaceMenu(prefix: "aere.atcTarget", select: { $0.selectTarget($1) }) ?? NSMenu() }
        fallbackPicker.menuProvider = { [weak self] in
            self?.spaceMenu(prefix: "aere.atcFallback", select: { card, id in
                card.atc.setFallback(spaceID: id)
                card.reload()
            }) ?? NSMenu()
        }
        listScroll.documentView = list
        listScroll.drawsBackground = false
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        listScroll.borderType = .noBorder
        listScroll.setAccessibilityIdentifier("aere.atcRuleList")
        moreLabel.identifier = NSUserInterfaceItemIdentifier("aere.atcMoreRules")
        moreLabel.setAccessibilityIdentifier("aere.atcMoreRules")
        [patternBox, kindPicker, targetPicker, addButton, errorBanner, rulesCaption, emptyLabel, listScroll, moreLabel,
         fallbackCaption, fallbackPicker, inAppLinksToggle, inAppLinksLabel].forEach(addSubview)
        reload()
        focus(patternBox.field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func name(of spaceID: UUID?) -> String {
        guard let spaceID else { return "Paper Plane" }
        return spacesProvider().first { $0.id == spaceID }?.name ?? "Deleted Space"
    }

    // MARK: Menus

    private func kindMenu() -> NSMenu {
        let menu = NSMenu()
        for kind in ATCMatchKind.allCases {
            menu.addAction(kind.label, "aere.atcKind.\(kind.rawValue)") { [weak self] in self?.selectKind(kind) }
        }
        return menu
    }

    /// "Little Arc" then every Space; identifiers `<prefix>.littleArc` and `<prefix>.<Space name>`.
    private func spaceMenu(prefix: String, select: @escaping (AirTrafficCard, UUID?) -> Void) -> NSMenu {
        let menu = NSMenu()
        menu.addAction("Paper Plane", "\(prefix).littleArc") { [weak self] in
            guard let self else { return }
            select(self, nil)
        }
        for space in spacesProvider() {
            menu.addAction(space.name, "\(prefix).\(space.name)") { [weak self] in
                guard let self else { return }
                select(self, space.id)
            }
        }
        return menu
    }

    func selectKind(_ kind: ATCMatchKind) {
        self.kind = kind
        kindPicker.title = "\(kind.label) ▾"
        errorBanner.message = nil
        needsLayout = true
    }

    func selectTarget(_ spaceID: UUID?) {
        targetSpaceID = spaceID
        targetPicker.title = "→ \(name(of: spaceID)) ▾"
        needsLayout = true
    }

    // MARK: Actions

    @objc private func addClicked() { addRule() }

    func addRule() {
        do {
            try atc.addRule(kind: kind, pattern: patternBox.field.stringValue, targetSpaceID: targetSpaceID)
            patternBox.field.stringValue = ""
            errorBanner.message = nil
            reload()
        } catch {
            errorBanner.message = error.localizedDescription
            needsLayout = true
            superview?.needsLayout = true
        }
    }

    func reload() {
        rows.forEach { $0.removeFromSuperview() }
        let spaceIDs = Set(spacesProvider().map(\.id))
        rows = atc.rules.prefix(Self.maxVisibleRows).enumerated().map { index, rule in
            let missing = rule.targetSpaceID.map { !spaceIDs.contains($0) } ?? false
            let row = ATCRuleRowView(index: index, rule: rule, targetName: name(of: rule.targetSpaceID),
                                     isTargetMissing: missing)
            row.toggle.target = self
            row.toggle.action = #selector(toggleRule(_:))
            row.toggle.tag = index
            row.moveUpButton.target = self
            row.moveUpButton.action = #selector(moveRuleUp(_:))
            row.moveUpButton.tag = index
            row.deleteButton.target = self
            row.deleteButton.action = #selector(deleteRule(_:))
            row.deleteButton.tag = index
            list.addSubview(row)
            return row
        }
        emptyLabel.isHidden = !rows.isEmpty
        let hidden = atc.rules.count - rows.count
        moreLabel.stringValue = hidden > 0 ? "+ \(hidden.formatted()) more rules (only the first \(rows.count) are listed)" : ""
        moreLabel.isHidden = hidden <= 0
        let fallback = atc.fallbackSpaceID.flatMap { id in spaceIDs.contains(id) ? id : nil }
        fallbackPicker.title = "\(name(of: fallback)) ▾"
        needsLayout = true
        superview?.needsLayout = true
    }

    private func rule(at index: Int) -> ATCRuleRecord? {
        atc.rules.indices.contains(index) ? atc.rules[index] : nil
    }

    @objc private func toggleRule(_ sender: ScribbleToggle) {
        guard let rule = rule(at: sender.tag) else { return }
        atc.setEnabled(rule.id, sender.isOn)
        reload()
    }

    @objc private func moveRuleUp(_ sender: NSButton) {
        guard let rule = rule(at: sender.tag) else { return }
        atc.moveUp(rule.id)
        reload()
    }

    @objc private func inAppLinksToggled(_ sender: ScribbleToggle) {
        atc.setRoutesInAppLinks(sender.isOn)
    }

    @objc private func deleteRule(_ sender: NSButton) {
        guard let rule = rule(at: sender.tag) else { return }
        atc.deleteRule(rule.id)
        reload()
    }

    // MARK: Layout

    private let fieldHeight: CGFloat = 36
    private let width: CGFloat = 440

    private var bannerHeight: CGFloat { errorBanner.height(forWidth: width - 2 * Self.padding) }

    /// Up to `visibleListRows` rows tall; more scroll.
    private var listViewportHeight: CGFloat {
        rows.isEmpty ? 24 : CGFloat(min(rows.count, Self.visibleListRows)) * ATCRuleRowView.height
    }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        var h = 16 + titleLabel.fittingSize.height + 14
        h += fieldHeight + 10 + addButton.intrinsicContentSize.height + 8
        let banner = bannerHeight
        if banner > 0 { h += banner + 6 }
        h += 22 + listViewportHeight + 12
        if !moreLabel.isHidden { h += moreLabel.fittingSize.height + 6 }
        h += fallbackPicker.intrinsicContentSize.height
        h += 10 + inAppLinksRowHeight
        h += Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(width, maxWidth), height: h)
    }

    private var inAppLinksRowHeight: CGFloat {
        inAppLinksLabel.preferredMaxLayoutWidth = width - 2 * Self.padding - 28
        return max(24, inAppLinksLabel.fittingSize.height)
    }

    override func layout() {
        super.layout()
        let rect = contentRect
        patternBox.frame = NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: fieldHeight)
        var y = patternBox.frame.maxY + 10
        let kindSize = kindPicker.intrinsicContentSize
        kindPicker.frame = NSRect(x: rect.minX, y: y, width: kindSize.width, height: kindSize.height)
        let targetSize = targetPicker.intrinsicContentSize
        targetPicker.frame = NSRect(x: kindPicker.frame.maxX + 8, y: y, width: targetSize.width, height: targetSize.height)
        let addSize = addButton.intrinsicContentSize
        addButton.frame = NSRect(x: rect.maxX - addSize.width, y: y, width: addSize.width, height: addSize.height)
        y += addSize.height + 8
        let banner = bannerHeight
        errorBanner.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: banner)
        if banner > 0 { y += banner + 6 }
        rulesCaption.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: rulesCaption.fittingSize.height)
        y += 22
        emptyLabel.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: emptyLabel.fittingSize.height)
        let viewport = listViewportHeight
        listScroll.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: viewport)
        let rowWidth = listScroll.contentSize.width
        list.frame = NSRect(x: 0, y: 0, width: rowWidth, height: CGFloat(rows.count) * ATCRuleRowView.height)
        for (index, row) in rows.enumerated() {
            row.frame = NSRect(x: 0, y: CGFloat(index) * ATCRuleRowView.height, width: rowWidth, height: ATCRuleRowView.height)
        }
        y += viewport + 12
        if !moreLabel.isHidden {
            let height = moreLabel.fittingSize.height
            moreLabel.frame = NSRect(x: rect.minX, y: y - 6, width: rect.width, height: height)
            y += height + 6
        }
        let pickerSize = fallbackPicker.intrinsicContentSize
        let captionHeight = fallbackCaption.fittingSize.height
        fallbackCaption.frame = NSRect(x: rect.minX, y: y + (pickerSize.height - AereTheme.shadowOffset - captionHeight) / 2,
                                       width: fallbackCaption.fittingSize.width, height: captionHeight)
        fallbackPicker.frame = NSRect(x: fallbackCaption.frame.maxX + 10, y: y, width: pickerSize.width,
                                      height: pickerSize.height)
        y += pickerSize.height + 10
        let rowHeight = inAppLinksRowHeight
        inAppLinksToggle.frame = NSRect(x: rect.minX - 3, y: y + (rowHeight - 24) / 2, width: 24, height: 24)
        inAppLinksLabel.preferredMaxLayoutWidth = rect.width - 28
        let labelHeight = inAppLinksLabel.fittingSize.height
        inAppLinksLabel.frame = NSRect(x: rect.minX + 28, y: y + (rowHeight - labelHeight) / 2, width: rect.width - 28,
                                       height: labelHeight)
    }
}
