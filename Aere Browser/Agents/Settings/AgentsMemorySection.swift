//
//  AgentsMemorySection.swift
//  Aere Browser
//
//  (2026-12-25) Settings ▸ AI Agents ▸ What agents can do: what agents remember across chats outside projects (`ChatMemory`).
//
//  `AgentsMemoryRow`, the switch and what is saved:
//    `aere.settings.agents.remember`        "Remember across chats" (key `aere.agents.remember`, ON by default)
//    `aere.settings.agents.notesToggle`     "N notes ›" / "Hide notes" (value "shown" | "hidden", folded by default): unfolds
//  `AgentsMemorySection`, the notes, as in a project's Context tab (`ProjectMemoryRowView`, `MemoryNoteEditing`):
//    `aere.settings.agents.notes`           the section (value: the number of notes)
//    `aere.settings.agents.note.<n>`        a row: the index, then the notes, newest change first
//    `aere.settings.agents.notesEmpty`      while there are none
//    `aere.settings.agents.notesProfile`    whose notes, with more than one profile
//    `aere.settings.agents.noteAdd` / `aere.settings.agents.notesForget`   "New Note…" / "Forget Everything…" (asks:
//                                           `aere.settings.agents.notesForgetAsk`)
//

import AppKit
import Foundation

final class AgentsMemoryRow: AgentsRowsSection {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private(set) var toggle: ScribbleToggle!
    private(set) var notesButton: ScribbleNSButton!
    /// The page folds or unfolds the notes.
    var onToggleNotes: (() -> Void)?

    init() {
        super.init(title: "Remember across chats", identifier: "aere.settings.agents.memory")
        toggle = ScribbleToggle(identifier: "aere.settings.agents.remember", label: "Remember across chats", target: self, action: #selector(toggled))
        toggle.look = .onOff
        notesButton = ScribbleNSButton.flat("Notes ›", identifier: "aere.settings.agents.notesToggle", target: self, action: #selector(notesPressed))
        let row = SettingsRowView(rowID: "aere.settings.agents.remember", label: "Remember across chats", controls: [notesButton, toggle])
        row.otherWords = "memory notes forget"
        setRows([row])
        refresh()
    }

    override func refresh() { toggle.isOn = AereSettings.shared.agentsRemember }

    @objc private func toggled() { AereSettings.shared.setAgentsRemember(toggle.isOn) }
    @objc private func notesPressed() { onToggleNotes?() }

    func update(count: Int, shown: Bool) {
        let title = shown ? "Hide notes" : count == 1 ? "1 note ›" : "\(count) notes ›"
        if notesButton.title != title {
            notesButton.title = title
            notesButton.setAccessibilityLabel(title)
            notesButton.invalidateIntrinsicContentSize()
            notesButton.settingsHeightChanged()  // Its row makes room for it.
        }
        notesButton.setAccessibilityValue(shown ? "shown" : "hidden")
    }
}

final class AgentsMemorySection: AgentsSectionView {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private(set) var rows: [ProjectMemoryRowView] = []
    private let keyed = KeyedItemList(markIdentifier: "aere.settings.agents.noteFocusMark")
    let emptyLabel = ScribbleLabels.body("Nothing yet.", size: 12, swatch: .settingsInkSecondary)
    let profileButton = ScribbleMenuButton.popUp(identifier: "aere.settings.agents.notesProfile", title: "", label: "Whose notes")
    private(set) var addButton: ScribbleNSButton!
    private(set) var forgetButton: ScribbleNSButton!
    /// Told the number of notes after each look at them.
    var onNotesCounted: ((Int) -> Void)?
    private(set) var noteCount = 0
    private var picked: UUID?
    private var observer: NSObjectProtocol?

    init() {
        super.init(title: "Notes", identifier: "aere.settings.agents.notes")
        ScribbleLabels.identify(emptyLabel, "aere.settings.agents.notesEmpty")
        addButton = ScribbleNSButton.flat("New Note…", identifier: "aere.settings.agents.noteAdd", target: self, action: #selector(addPressed))
        forgetButton = ScribbleNSButton.flat("Forget Everything…", identifier: "aere.settings.agents.notesForget", target: self,
                                             action: #selector(forgetPressed))
        profileButton.menuProvider = { [weak self] in self?.profileMenu() ?? NSMenu() }
        [emptyLabel, profileButton, addButton, forgetButton].forEach(addSubview)
        observer = NotificationCenter.default.addObserver(forName: ProjectMemoryTool.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    isolated deinit { [observer, closing].forEach { $0.map(NotificationCenter.default.removeObserver) } }

    // MARK: Whose

    private var workspace: Workspace? { AereAppController.shared.workspace }
    private var profiles: [Profile] { workspace?.visibleProfiles ?? [] }

    /// The profile whose notes show: the one picked, else the front window's.
    var profileID: UUID? {
        let current = workspace?.defaultSpace.profileID
        return [picked, current].compactMap { $0 }.first { id in profiles.contains { $0.id == id } } ?? profiles.first?.id
    }

    private func profileMenu() -> NSMenu {
        let menu = NSMenu()
        for (index, profile) in profiles.enumerated() {
            let item = ClosureMenuItem(title: profile.name, identifier: "aere.settings.agents.notesProfile.\(index)") { [weak self] in
                self?.picked = profile.id
                self?.refresh()
            }
            item.state = profile.id == profileID ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    // MARK: The notes

    private var notes: MemoryNoteEditing? {
        guard let id = profileID else { return nil }
        let notes = MemoryNoteEditing(owner: id, place: "memory", goneText: "The profile is gone") {
            AereAppController.shared.workspace?.profiles.contains { $0.id == id } ?? false
        }
        notes.window = { [weak self] in self?.window }
        notes.present = { [weak self] in self?.present($0, beside: $1) }
        notes.dismiss = { [weak self] in self?.dismissCard() }
        notes.say = { [weak self] in ItemUndoToast.say($0, in: self?.window) }
        return notes
    }

    override func refresh() {
        let items = profileID.map(ProjectMemoryTool.items) ?? []
        profileButton.isHidden = profiles.count < 2
        profileButton.title = profiles.first { $0.id == profileID }?.name ?? ""
        // Rows are kept while the same notes show, so a save elsewhere doesn't take the keyboard from its row.
        if rows.map(\.itemID) != items.map(\.file) {
            keyed.update {
                rows.forEach { $0.removeFromSuperview() }
                rows = items.enumerated().map(makeRow)
                return rows
            }
        }
        for (row, item) in zip(rows, items) { row.apply(item) }
        noteCount = items.count { !$0.isIndex }
        setAccessibilityValue("\(noteCount)")
        emptyLabel.isHidden = !items.isEmpty
        forgetButton.isHidden = items.isEmpty
        AgentsLayout.setControls(in: self, enabled: agentsOn)
        onNotesCounted?(noteCount)
        relayout()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { refresh() }
    }

    private func makeRow(_ index: Int, _ item: ProjectContextView.MemoryItem) -> ProjectMemoryRowView {
        let row = ProjectMemoryRowView(item: item, identifier: "aere.settings.agents.note.\(index)")
        let file = item.file
        row.onOpen = { [weak self] in self?.notes?.edit(file) }
        if !item.isIndex {
            row.onRename = { [weak self, weak row] in row.map { self?.notes?.rename(file, at: $0) } }
            row.onDelete = { [weak self] in self?.notes?.delete(file) }
        }
        row.onShowInFinder = { [weak self] in self?.notes?.showInFinder(file) }
        row.versions = { [weak self] in self?.notes?.versions(file) ?? [] }
        row.onRestore = { [weak self] in self?.notes?.restore(file, from: $0) }
        addSubview(row)
        return row
    }

    @objc private func addPressed() { notes?.edit(nil) }

    @objc private func forgetPressed() {
        guard let id = profileID else { return }
        let what = noteCount == 1 ? "1 note" : "\(noteCount) notes"
        ItemDeleteConfirm.ask("Forget everything? The \(what) and their earlier versions go, for every agent. This can’t be undone.",
                              identifier: "aere.settings.agents.notesForgetAsk", deleteTitle: "Forget", at: forgetButton) {
            ProjectMemoryStore.removeAll(at: ProjectMemoryTool.folder(for: id))
            ProjectMemoryTool.changed(id)
        }
    }

    // MARK: The card

    private(set) var cardLayer: OverlayView?
    private var closing: NSObjectProtocol?

    /// Over the Settings window, as a browser window shows its cards.
    private func present(_ card: OverlayCardView, beside view: NSView?) {
        guard let host = window?.contentView else { return }
        dismissCard()
        // (Mini, 2026-12-25) Behind it are buttons that sign an agent out.
        card.keepsTabInside = true
        let layer = OverlayView(card: card, placement: view.map { .anchored(host.convert($0.bounds, from: $0)) } ?? .centered)
        layer.onDismiss = { [weak self] in self?.dismissCard() }
        layer.frame = host.bounds
        layer.autoresizingMask = [.width, .height]
        host.addSubview(layer)
        cardLayer = layer
        // The Settings window is shown again as it was closed.
        closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismissCard() }
        }
        layer.needsLayout = true
        layer.layoutSubtreeIfNeeded()
        layer.wantsLayer = true
        guard let plan = AereMotion.plan(.overlayIn, window: window), let shown = layer.layer else { return }
        AereMotion.start(.overlayIn, plan: plan, steps: [.init(layer: shown, keyPath: "opacity", from: Float(0), to: Float(1))])
    }

    private func dismissCard() {
        guard let layer = cardLayer else { return }
        cardLayer = nil
        closing.map(NotificationCenter.default.removeObserver)
        closing = nil
        ItemDeleteConfirm.withdraw(askedIn: layer)
        layer.markOutgoing()
        if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: layer) { window?.makeFirstResponder(nil) }
        layer.card.overlayDidDismiss()
        guard let plan = AereMotion.plan(.overlayOut, window: window), let shown = layer.layer else { return layer.removeFromSuperview() }
        AereMotion.start(.overlayOut, plan: plan, steps: [.init(layer: shown, keyPath: "opacity", from: Float(1), to: Float(0))]) {
            layer.removeFromSuperview()
        }
    }

    // MARK: Layout

    override func height(forWidth width: CGFloat) -> CGFloat { plan(width: width, apply: false) }

    override func layout() {
        super.layout()
        _ = plan(width: bounds.width, apply: true)
    }

    private func plan(width: CGFloat, apply: Bool) -> CGFloat {
        var y = headerBlock(width: width, apply: apply)
        if !profileButton.isHidden {
            let size = profileButton.intrinsicContentSize
            if apply { profileButton.frame = NSRect(x: 0, y: y, width: size.width, height: size.height) }
            y += size.height + 8
        }
        if !emptyLabel.isHidden {
            let height = AgentsLayout.height(of: emptyLabel, width: width)
            if apply { emptyLabel.frame = NSRect(x: 0, y: y, width: width, height: height) }
            y += height + 8
        }
        for row in rows {
            if apply { row.frame = NSRect(x: 0, y: y, width: width, height: ProjectMemoryRowView.preferredHeight) }
            y += ProjectMemoryRowView.preferredHeight + 2
        }
        let add = addButton.intrinsicContentSize, forget = forgetButton.intrinsicContentSize
        if apply {
            addButton.frame = NSRect(x: 0, y: y + 4, width: add.width, height: add.height)
            forgetButton.frame = NSRect(x: width - forget.width, y: y + 4, width: forget.width, height: forget.height)
        }
        return y + 4 + add.height
    }
}
