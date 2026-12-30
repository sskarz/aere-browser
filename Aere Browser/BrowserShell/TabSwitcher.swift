//
//  TabSwitcher.swift
//  Aere Browser
//
//  (2026-12-10) ⌃Tab / ⌃⇧Tab: switch between tabs in recently-used order, as Arc and Zen do. Hold ⌃ and the
//  card (`aere.tabSwitcherCard`) lists this window's recent tabs; Tab / ⇧Tab (or the arrow keys) move the
//  highlight, releasing ⌃ opens the highlighted one, Esc or a click outside cancels. A quick tap (⌃ released
//  before `showDelay`) swaps to the previous tab without the card ever appearing.
//
//  Pieces:
//  - `RecentTabsList`: the window's most-recently-selected item ids (memory only, fed from `refreshSelection`),
//    plus the candidates the card shows: this profile's items in that order, then the current Space's tabs in
//    sidebar order so the list is never just one row.
//  - `TabSwitcherController`: the session state machine. `begin(step:)` is the ⌃Tab key; `flagsChanged` sees ⌃
//    go up; `handleKey` takes Esc / arrows / Return while a session runs (before any other responder).
//  - `TabSwitcherCard`: the Scribble card, an `OverlayCardView` placed with the usual overlay machinery, so it
//    never takes the keyboard (the web field that had focus keeps it until the switch).
//

import AppKit
import SwiftUI

/// The window's selection history.
@MainActor
final class RecentTabsList {
    /// Most recent first.
    private(set) var order: [UUID] = []
    static let limit = 40
    /// Rows the card shows at most.
    static let visibleLimit = 9

    func noteSelected(_ id: UUID?) {
        guard let id, order.first != id else { return }
        order.removeAll { $0 == id }
        order.insert(id, at: 0)
        if order.count > Self.limit { order.removeLast(order.count - Self.limit) }
    }

    /// Forget items that no longer exist in `workspace`.
    func prune(in workspace: Workspace) {
        order.removeAll { workspace.items[$0] == nil }
    }

    /// The items the switcher cycles through, current one first.
    func candidates(in workspace: Workspace, space: Space, selected: UUID?) -> [UUID] {
        let profileID = space.profileID
        func isValid(_ id: UUID) -> Bool {
            guard let item = workspace.items[id], item.isSelectable, item.profileID == profileID else { return false }
            return item.section == .favorite || item.spaceID != nil
        }
        var result: [UUID] = []
        if let selected, isValid(selected) { result.append(selected) }
        for id in order where result.count < Self.visibleLimit && !result.contains(id) && isValid(id) { result.append(id) }
        // (QA #1110) Stop at the card's size: a Space with thousands of tabs must not cost a quadratic scan per ⌃Tab.
        if result.count < Self.visibleLimit {
            for item in workspace.visibleTabItems(in: space) where !result.contains(item.id) && isValid(item.id) {
                result.append(item.id)
                if result.count >= Self.visibleLimit { break }
            }
        }
        return result
    }
}

/// What a row shows.
struct TabSwitcherEntry {
    var title: String
    var spaceName: String
    var kind: SidebarItemKind
    var favicon: NSImage?
    var isCurrent: Bool
}

@MainActor
final class TabSwitcherController {
    /// How long ⌃ must stay down before the card appears (a quick tap swaps without it). Tests may shorten it.
    nonisolated(unsafe) static var showDelay: TimeInterval = 0.2

    weak var owner: BrowserWindowController?
    private(set) var isActive = false
    private(set) var items: [UUID] = []
    private(set) var index = 0
    private(set) var card: TabSwitcherCard?
    private var showWork: DispatchWorkItem?
    /// The modifiers the binding is held with (⌃ by default; ⌘ or ⌥ chords when the user rebound it): the session
    /// lasts while they are all held.
    private var holdModifiers: NSEvent.ModifierFlags = .control
    private static let holdMask: NSEvent.ModifierFlags = [.control, .command, .option]
    /// Sessions that opened a card / swapped without one / were cancelled (tests).
    private(set) var cardsShown = 0
    private(set) var quickSwaps = 0
    private(set) var cancelled = 0

    var highlightedID: UUID? { isActive && items.indices.contains(index) ? items[index] : nil }

    // MARK: Session

    /// ⌃Tab (`step` +1) / ⌃⇧Tab (−1): starts a session, or moves the highlight of the running one.
    func begin(step: Int) {
        guard let owner else { return }
        if isActive {
            move(step)
            showCardNow()
            return
        }
        owner.commandBar.dismiss()
        let list = owner.recentTabs.candidates(in: owner.workspace, space: owner.currentSpace, selected: owner.selectedItemID)
        guard list.count > 1 else { return }
        items = list
        index = step >= 0 ? 1 : list.count - 1
        isActive = true
        owner.noteMove(.recent)
        holdModifiers = Self.holdModifiers(forStep: step)
        let work = DispatchWorkItem { [weak self] in self?.showCardNow() }
        showWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.showDelay, execute: work)
    }

    /// (QA #1111) ⌘ chords reach the window as key equivalents before `sendEvent`, so the key-down handler never sees
    /// them: the modifiers come from the event being dispatched, else from the binding itself.
    private static func holdModifiers(forStep step: Int) -> NSEvent.ModifierFlags {
        if let event = NSApp.currentEvent, event.type == .keyDown {
            let held = event.modifierFlags.intersection(holdMask)
            if !held.isEmpty { return held }
        }
        let shortcut: BrowserShortcut = step >= 0 ? .recentTabs : .recentTabsBackward
        var held: NSEvent.ModifierFlags = []
        if let combo = AereSettings.shared.shortcuts.combos(for: shortcut).first {
            if combo.modifiers.contains(.control) { held.insert(.control) }
            if combo.modifiers.contains(.command) { held.insert(.command) }
            if combo.modifiers.contains(.option) { held.insert(.option) }
        }
        return held.isEmpty ? .control : held
    }

    private func move(_ step: Int) {
        guard !items.isEmpty else { return }
        index = ((index + step) % items.count + items.count) % items.count
        card?.select(index)
    }

    private func showCardNow() {
        guard isActive, card == nil, let owner else { return }
        showWork?.cancel()
        showWork = nil
        let card = TabSwitcherCard(entries: entries())
        card.select(index)
        card.onChoose = { [weak self] row in
            guard let self, self.isActive else { return }
            self.index = row
            self.commit()
        }
        card.onDidDismiss = { [weak self, weak card] in
            // The overlay went away under the session (a click outside, another card replacing it).
            guard let self, self.card === card else { return }
            self.card = nil
            if self.isActive { self.finish(cancelled: true) }
        }
        self.card = card
        cardsShown += 1
        owner.presentCard(card, .centered, identifier: "aere.tabSwitcher")
    }

    private func entries() -> [TabSwitcherEntry] {
        guard let owner else { return [] }
        let workspace = owner.workspace
        return items.compactMap { id in
            guard let item = workspace.items[id] else { return nil }
            let space = item.spaceID.flatMap(workspace.space(_:))?.name ?? "Favorites"
            return TabSwitcherEntry(title: item.displayTitle, spaceName: space, kind: item.kind,
                                    favicon: item.tab?.state.shownIcon, isCurrent: id == owner.selectedItemID)
        }
    }

    /// ⌃ went up (or a row was clicked): opens the highlighted item.
    func commit() {
        guard isActive, let owner else { return }
        let target = highlightedID
        let hadCard = card != nil
        finish(cancelled: false)
        guard let target else { return }
        if !hadCard { quickSwaps += 1 }
        if target != owner.selectedItemID { _ = owner.reveal(itemID: target) }
    }

    func cancel() {
        guard isActive else { return }
        finish(cancelled: true)
    }

    private func finish(cancelled wasCancelled: Bool) {
        showWork?.cancel()
        showWork = nil
        isActive = false
        items = []
        index = 0
        if wasCancelled { cancelled += 1 }
        guard let card else { return }
        self.card = nil
        if let owner, owner.rootView.overlay?.card === card { owner.dismissOverlay() }
    }

    /// The workspace changed under a session: drop what vanished; too few left ends it.
    func workspaceChanged() {
        guard isActive, let owner else { return }
        let highlighted = highlightedID
        let remaining = items.filter { owner.workspace.items[$0].map { $0.isSelectable } ?? false }
        if remaining.count < 2 {
            finish(cancelled: true)
            return
        }
        guard remaining != items else { return }
        items = remaining
        index = highlighted.flatMap { remaining.firstIndex(of: $0) } ?? min(index, remaining.count - 1)
        card?.setEntries(entries())
        card?.select(index)
    }

    // MARK: Events

    /// Every flags change the window sees: ⌃ released opens the highlighted tab.
    func flagsChanged(_ flags: NSEvent.ModifierFlags) {
        guard isActive, !flags.contains(holdModifiers) else { return }
        commit()
    }

    /// Key-downs while a session runs; true when consumed.
    func handleKey(_ event: NSEvent) -> Bool {
        guard isActive else { return false }
        // The held modifiers are not down any more (their release never reached us): the keys are ordinary again.
        guard event.modifierFlags.contains(holdModifiers) else {
            commit()
            return false
        }
        // (QA #1111) The binding's own key (⌃Tab, or whatever it was rebound to) moves the highlight through the
        // shortcut path; it must not read as "some other key" and cancel.
        if let shortcut = BrowserShortcut.match(event), shortcut == .recentTabs || shortcut == .recentTabsBackward { return false }
        switch event.keyCode {
        case 53:  // Esc
            cancel()
            return true
        case 36, 76:  // Return
            commit()
            return true
        case 123, 126:  // ← ↑
            move(-1)
            showCardNow()
            return true
        case 124, 125:  // → ↓
            move(1)
            showCardNow()
            return true
        default:
            cancel()
            return false
        }
    }
}

// MARK: - Card

final class TabSwitcherCard: OverlayCardView {
    private var entries: [TabSwitcherEntry]
    private var rows: [TabSwitcherRowView] = []
    private(set) var selectedIndex = 0
    var onChoose: ((Int) -> Void)?
    var onDidDismiss: (() -> Void)?

    static let rowHeight: CGFloat = 34

    init(entries: [TabSwitcherEntry]) {
        self.entries = entries
        super.init(identifier: "aere.tabSwitcherCard", title: "Recent Tabs")
        rebuildRows()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func overlayDidDismiss() { onDidDismiss?() }

    /// Shown only while ⌃ is held, so a click beside it (which carries ⌃) cancels it, as it always did.
    override var controlClickIsRightClick: Bool { false }

    func setEntries(_ entries: [TabSwitcherEntry]) {
        self.entries = entries
        rebuildRows()
        needsLayout = true
        superview?.needsLayout = true
    }

    func select(_ index: Int) {
        selectedIndex = index
        for (position, row) in rows.enumerated() { row.isSelectedRow = position == index }
        setAccessibilityValue(String(index))
    }

    private func rebuildRows() {
        rows.forEach { $0.removeFromSuperview() }
        rows = entries.enumerated().map { position, entry in
            let row = TabSwitcherRowView(entry: entry, position: position)
            row.onActivate = { [weak self] in self?.onChoose?(position) }
            addSubview(row)
            return row
        }
        select(min(selectedIndex, max(0, rows.count - 1)))
    }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let height = 16 + titleLabel.fittingSize.height + 14 + CGFloat(rows.count) * Self.rowHeight
            + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(380, maxWidth), height: height)
    }

    override func layout() {
        super.layout()
        let area = contentRect
        for (position, row) in rows.enumerated() {
            row.frame = NSRect(x: area.minX, y: area.minY + CGFloat(position) * Self.rowHeight, width: area.width,
                               height: Self.rowHeight - 2)
        }
    }
}

final class TabSwitcherRowView: PressableRowView {
    let entry: TabSwitcherEntry
    var onActivate: (() -> Void)?
    var isSelectedRow = false {
        didSet {
            guard isSelectedRow != oldValue else { return }
            setAccessibilityValue(isSelectedRow ? "selected" : "")
            needsDisplay = true
        }
    }

    init(entry: TabSwitcherEntry, position: Int) {
        self.entry = entry
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.tabSwitcher.row.\(position)", label: entry.title)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func activate(byPointer pointer: Bool) { onActivate?() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: identifier?.rawValue ?? "tabSwitcherRow")
        let face = bounds.insetBy(dx: 1, dy: 1)
        if isSelectedRow {
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 8, seed: seed, wobble: 0.4, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.45)!)
            ctx.fillPath()
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 8, seed: seed, wobble: 0.4, outline: true).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.setLineWidth(AereTheme.hairline)
            ctx.strokePath()
        } else if isHovering {
            ctx.addPath(ScribblePen.roughRoundedRect(face, radius: 8, seed: seed, wobble: 0.4, outline: false).cgPath)
            ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.3)!)
            ctx.fillPath()
        }
        let badge = CGRect(x: face.minX + 10, y: face.midY - 8, width: 16, height: 16)
        if let favicon = entry.favicon {
            favicon.draw(in: badge, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                         hints: [.interpolation: NSImageInterpolation.high.rawValue])
        } else if entry.kind == .easel || entry.kind == .note {
            ctx.addPath((entry.kind == .easel ? ScribbleGlyph.easel : ScribbleGlyph.note).path(in: badge, seed: seed))
            ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.setLineWidth(1.2)
            ctx.setLineCap(.round)
            ctx.strokePath()
        } else {
            ctx.addPath(ScribblePen.loop(in: badge, seed: seed, extraTurn: 0.1, tilt: 0, drift: 0.02, wobble: 0.03).cgPath)
            ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
            ctx.setLineWidth(1.2)
            ctx.strokePath()
        }
        let space = entry.spaceName as NSString
        let spaceAttributes: [NSAttributedString.Key: Any] = [
            .font: AereTheme.nsBodyFont(size: 11), .foregroundColor: AereTheme.Swatch.inkSecondary.resolved(dark: dark),
        ]
        let spaceSize = space.size(withAttributes: spaceAttributes)
        let spaceWidth = min(spaceSize.width, 90)
        let spaceRect = CGRect(x: face.maxX - 10 - spaceWidth, y: face.midY - spaceSize.height / 2, width: spaceWidth,
                               height: spaceSize.height)
        let truncating = NSMutableParagraphStyle()
        truncating.lineBreakMode = .byTruncatingTail
        space.draw(in: spaceRect, withAttributes: spaceAttributes.merging([.paragraphStyle: truncating]) { $1 })
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: AereTheme.nsBodyFont(size: 13, weight: entry.isCurrent ? .semibold : .regular),
            .foregroundColor: AereTheme.Swatch.ink.resolved(dark: dark), .paragraphStyle: truncating,
        ]
        let titleHeight = ("Ag" as NSString).size(withAttributes: titleAttributes).height
        let titleRect = CGRect(x: badge.maxX + 8, y: face.midY - titleHeight / 2,
                               width: max(0, spaceRect.minX - badge.maxX - 16), height: titleHeight)
        (entry.title as NSString).draw(in: titleRect, withAttributes: titleAttributes)
    }
}
