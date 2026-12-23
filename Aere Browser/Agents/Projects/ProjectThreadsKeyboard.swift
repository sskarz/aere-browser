//
//  ProjectThreadsKeyboard.swift
//  Aere Browser
//
//  (Managing things) The keyboard in the threads panel's list: ↓ in its search field goes to the first row, with the focus line
//  round it. Arrows move (← → along the artifacts' cards), Return renames a thread or an artifact, ⌘↓ opens it, ⌫ deletes it;
//  Esc goes back to the composer, ↑ on the first row to the search field.
//

import AppKit

final class ProjectThreadsKeyboard: NSView {
    enum Target: Hashable {
        case thread(ProjectThreadsModel.RowID)
        case artifact(UUID)

        /// The same for a thread that falls asleep or wakes up.
        var key: UUID { switch self { case .thread(let id): id.key; case .artifact(let id): id } }
    }

    private unowned let panel: ProjectThreadsPanel
    let mark = ItemFocusMark(identifier: "aere.threads.focusMark")
    /// What the keys act on, and where it was (for when it goes).
    private(set) var target: Target?
    private var line = 0
    private var column = 0
    /// Only `focusFirst` lets it in: AppKit must not pick it by itself, and make ⌫ be about a row nobody chose.
    private var isEntering = false
    var keys: ((Target) -> ItemRowKeys)?
    var onLeaveTop: (() -> Void)?
    var onEscape: (() -> Void)?

    init(panel: ProjectThreadsPanel) {
        self.panel = panel
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.threads.keyboard")
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var isFocused: Bool { window?.firstResponder === self }
    override var acceptsFirstResponder: Bool { isEntering }
    override var canBecomeKeyView: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// False: nothing is listed.
    @discardableResult
    func focusFirst() -> Bool {
        guard let first = panel.keyTargets.first?.first else { return false }
        isEntering = true
        window?.makeFirstResponder(self)
        isEntering = false
        guard isFocused else { return false }
        show(first)
        return true
    }

    override func resignFirstResponder() -> Bool {
        mark.removeFromSuperview()
        return true
    }

    /// The list was made again: the line stays on its row, or goes to the one that took its place.
    func rowsDidChange() {
        guard isFocused, let target else { return }
        let lines = panel.keyTargets
        if let same = lines.joined().first(where: { $0.key == target.key }) { return show(same) }
        guard let last = lines.indices.last else {
            self.target = nil
            mark.removeFromSuperview()
            return
        }
        let next = lines[min(line, last)]
        show(next[min(column, next.count - 1)])
    }

    /// A row's view was given a row (views are used again as the list scrolls).
    func viewWasSet(_ view: NSView, to shown: Target) {
        if isFocused, shown == target { mark.mark(view) } else if mark.superview === view { mark.removeFromSuperview() }
    }

    private func show(_ next: Target) {
        target = next
        for (index, targets) in panel.keyTargets.enumerated() {
            if let place = targets.firstIndex(of: next) { (line, column) = (index, place) }
        }
        guard let view = panel.view(for: next) else { return mark.removeFromSuperview() }
        mark.mark(view)
        NSAccessibility.post(element: view, notification: .focusedUIElementChanged)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape?(); return }
        if event.keyCode == 48 { onLeaveTop?(); return }  // Tab, ⇧Tab
        guard let target else { return super.keyDown(with: event) }
        if keys?(target).handle(event) == true { return }
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return super.keyDown(with: event) }
        // ↓ on the last row before "Show more" opens the group and goes on.
        if event.keyCode == 125 { panel.showMore(after: target) }
        let lines = panel.keyTargets
        guard lines.indices.contains(line) else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 123: if column > 0 { show(lines[line][column - 1]) }
        case 124: if column + 1 < lines[line].count { show(lines[line][column + 1]) }
        case 125: if line + 1 < lines.count { show(lines[line + 1][min(column, lines[line + 1].count - 1)]) }
        case 126: if line > 0 { show(lines[line - 1][min(column, lines[line - 1].count - 1)]) } else { onLeaveTop?() }
        default: super.keyDown(with: event)
        }
    }
}

extension ProjectThreadsPanel {
    /// What is listed, line by line: a thread is a line, the shelf's cards are one, the grid's are in twos.
    var keyTargets: [[ProjectThreadsKeyboard.Target]] {
        items.compactMap { item in
            switch item {
            case .row(let row): [.thread(row.id)]
            case .shelf(let showsCards): showsCards && !shelf.state.items.isEmpty ? shelf.state.items.map { .artifact($0.id) } : nil
            case .artifacts(let pair): pair.map { .artifact($0.id) }
            default: nil
            }
        }
    }

    /// Lists the rest of a long group when `target` is the last row before its "Show more".
    func showMore(after target: ProjectThreadsKeyboard.Target) {
        let index = items.firstIndex { if case .row(let row) = $0 { target == .thread(row.id) } else { false } }
        guard let index, items.indices.contains(index + 1), case .more(let group, _) = items[index + 1] else { return }
        showAll(group)
    }

    /// Its view, scrolled to.
    func view(for target: ProjectThreadsKeyboard.Target) -> NSView? {
        let index = items.firstIndex { item in
            switch (item, target) {
            case (.row(let row), .thread(let id)): row.id == id
            case (.shelf, .artifact(let id)): shelf.state.items.contains { $0.id == id }
            case (.artifacts(let pair), .artifact(let id)): pair.contains { $0.id == id }
            default: false
            }
        }
        guard let index else { return nil }
        layoutSubtreeIfNeeded()
        table.scrollRowToVisible(index)
        let row = table.view(atColumn: 0, row: index, makeIfNecessary: true)
        guard case .artifact(let id) = target else { return row }
        if let grid = row as? ArtifactGridRowView { return grid.cards.first { $0.item?.id == id } }
        row?.layoutSubtreeIfNeeded()
        return shelf.reveal(id)
    }
}
