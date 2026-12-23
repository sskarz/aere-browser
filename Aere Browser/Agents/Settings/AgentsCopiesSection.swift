//
//  AgentsCopiesSection.swift
//  Aere Browser
//
//  (Managing things, part 5) Settings ▸ AI Agents ▸ More ▸ "Saved copies": the folders Aere made for agents to work in and still
//  has (`AgentSavedCopies`). Show in Finder and Remove… from the row's buttons, its right-click menu, Return and ⌫. Removing
//  always asks, says what is nowhere else (`AgentCopyContents`), and moves the folder to the Trash. Nothing is read while Agents are
//  off or the page isn't shown.
//
//    `aere.settings.agents.copies`               the section
//    `aere.settings.agents.copiesEmpty`          note while there is none
//    `aere.settings.agents.copyRow.<n>`          one copy; `copy.<n>` its name (value: its path), `copyDetail.<n>` the line below
//    `aere.settings.agents.copyShow.<n>`         "Show in Finder"
//    `aere.settings.agents.copyRemove.<n>`       "Remove…" (off while a chat uses it or Undo needs it); its question is
//                                                `aere.settings.agents.copyRemoveAsk`
//    `aere.settings.agents.copiesMessage`        why one couldn't be removed
//

import AppKit
import Foundation

final class AgentsCopiesSection: AgentsSectionView {
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private struct Row {
        let copy: AgentSavedCopy
        let view: KeyedItemView
        let name: AgentsValueLabel
        let detail: AgentsValueLabel
        let show: ScribbleNSButton
        let remove: ScribbleNSButton
    }

    /// (Tests) Opens Finder on a folder.
    static var showInFinder: (URL) -> Void = { url in
        if !AereLaunchOptions.current.isXCTestHost { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    private var rows: [Row] = []
    private var contents: [String: AgentCopyContents] = [:]
    private var loading: Task<Void, Never>?
    private var loadedAt: Date?
    private let keyed = KeyedItemList(markIdentifier: "aere.settings.agents.copyFocusMark")
    let noteLabel = ScribbleLabels.body("Folders Aere made for agents to work in, and copies it kept because files in them weren’t committed.",
                                        size: 12, swatch: .settingsInkSecondary)
    let emptyLabel = ScribbleLabels.body("There are no saved copies.", size: 12, swatch: .settingsInkSecondary)
    let messageLabel = ScribbleLabels.body("", size: 12, swatch: .accent)

    init() {
        super.init(title: "Saved copies", identifier: "aere.settings.agents.copies")
        ScribbleLabels.identify(noteLabel, "aere.settings.agents.copiesNote")
        ScribbleLabels.identify(emptyLabel, "aere.settings.agents.copiesEmpty")
        ScribbleLabels.identify(messageLabel, "aere.settings.agents.copiesMessage")
        [noteLabel, emptyLabel, messageLabel].forEach {
            AgentsLayout.wrap($0)
            addSubview($0)
        }
        emptyLabel.isHidden = true
    }

    override func refresh() {
        guard agentsOn, window != nil else { return stopLoading() }
        if let loadedAt, Date().timeIntervalSince(loadedAt) < AgentsLayout.staleAfter { return }
        reload()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // (Shown again: the folders may have changed in Finder.)
        loadedAt = nil
        refresh()
    }

    private func stopLoading() {
        loading?.cancel()
        loading = nil
        loadedAt = nil
    }

    func reload() {
        guard agentsOn, window != nil else { return }
        loading?.cancel()
        loadedAt = Date()
        loading = Task { [weak self] in
            let copies = await AgentSavedCopies.load()
            guard !Task.isCancelled, let self else { return }
            self.render(copies)
            // One at a time: a big project takes git a while.
            for copy in copies {
                let found = await AgentCopyContents.check(copy.url)
                guard !Task.isCancelled else { return }
                self.contents[copy.id] = found
                self.renderDetails()
            }
        }
    }

    // MARK: Rows

    private func render(_ copies: [AgentSavedCopy]) {
        keyed.update {
            rows.forEach { $0.view.removeFromSuperview() }
            rows = copies.enumerated().map { makeRow($1, at: $0) }
            return rows.map(\.view)
        }
        let known = Set(copies.map(\.id))
        contents = contents.filter { known.contains($0.key) }
        emptyLabel.isHidden = !rows.isEmpty
        AgentsLayout.setControls(in: self, enabled: agentsOn)
        renderDetails()
    }

    private func makeRow(_ copy: AgentSavedCopy, at index: Int) -> Row {
        let name = AgentsLayout.valueLabel(copy.title, size: 13, swatch: .ink, weight: .medium)
        AgentsLayout.expose(name, "aere.settings.agents.copy.\(index)", value: copy.url.path)
        name.toolTip = copy.url.path
        let detail = AgentsLayout.valueLabel(size: 12)
        ScribbleLabels.identify(detail, "aere.settings.agents.copyDetail.\(index)")
        let show = ScribbleNSButton.flat("Show in Finder", identifier: "aere.settings.agents.copyShow.\(index)",
                                         target: self, action: #selector(showPressed(_:)))
        let remove = ScribbleNSButton.flat("Remove…", identifier: "aere.settings.agents.copyRemove.\(index)",
                                           target: self, action: #selector(removePressed(_:)))
        show.tag = index
        remove.tag = index
        show.setAccessibilityLabel("Show \(copy.title) in Finder")
        remove.setAccessibilityLabel("Remove \(copy.title)")
        let view = KeyedItemView(itemID: copy.id)
        ScribbleLabels.identify(view, "aere.settings.agents.copyRow.\(index)", label: copy.title)
        view.onOpen = { [weak self] in self?.show(copy) }
        view.onDelete = { [weak self] in self?.askRemove(copy) }
        view.itemMenu = { [weak self] in
            guard let self, self.agentsOn else { return ItemMenu() }
            return ItemMenu(open: [.init("Show in Finder", "aere.menu.savedCopy.show") { [weak self] in self?.show(copy) }],
                            delete: [.init("Remove…", "aere.menu.savedCopy.remove", isEnabled: AgentSavedCopies.use(of: copy) == nil) { [weak self] in
                                self?.askRemove(copy)
                            }])
        }
        [name, detail, show, remove].forEach(view.addSubview)
        addSubview(view)
        return Row(copy: copy, view: view, name: name, detail: detail, show: show, remove: remove)
    }

    private func renderDetails() {
        for row in rows {
            let use = AgentSavedCopies.use(of: row.copy)
            var parts = [use?.line ?? (row.copy.place == .kept ? "Kept" : "An agent worked here")]
            if let date = row.copy.date { parts.append(date.formatted(date: .abbreviated, time: .omitted)) }
            parts.append(contents[row.copy.id]?.line ?? "Checking…")
            row.detail.stringValue = parts.joined(separator: " · ")
            row.remove.isEnabled = agentsOn && use == nil
        }
        relayout()
    }

    // MARK: What a row does

    @objc private func showPressed(_ sender: NSButton) {
        if rows.indices.contains(sender.tag) { show(rows[sender.tag].copy) }
    }

    @objc private func removePressed(_ sender: NSButton) {
        if rows.indices.contains(sender.tag) { askRemove(rows[sender.tag].copy) }
    }

    private func show(_ copy: AgentSavedCopy) {
        guard agentsOn else { return }
        Self.showInFinder(copy.url)
    }

    /// Git is asked again first: the question says what is in the folder now.
    private func askRemove(_ copy: AgentSavedCopy) {
        guard agentsOn else { return }
        setMessage("")
        if let use = AgentSavedCopies.use(of: copy) { return setMessage(use.sentence(copy.title)) }
        Task { [weak self] in
            let found = await AgentCopyContents.check(copy.url)
            self?.ask(copy, found)
        }
    }

    private func ask(_ copy: AgentSavedCopy, _ found: AgentCopyContents) {
        guard agentsOn, window != nil, let row = rows.first(where: { $0.copy.id == copy.id }) else { return }
        contents[copy.id] = found
        renderDetails()
        ItemDeleteConfirm.ask(AgentSavedCopies.question(copy, contents: found, hasSavedChat: AgentSavedCopies.hasSavedChat(copy)),
                              identifier: "aere.settings.agents.copyRemoveAsk", deleteTitle: "Move to Trash", at: row.remove) { [weak self] in
            guard let self, self.agentsOn else { return }
            Task { [weak self] in
                do { try await AgentSavedCopies.remove(copy, asShown: found) } catch let changed as AgentSavedCopies.Changed {
                    self?.setMessage("\(copy.title) changed while Aere asked, so nothing was removed. Look at the question again.")
                    self?.ask(copy, changed.now)
                    return
                } catch {
                    self?.setMessage("Couldn’t remove \(copy.title). \(error.localizedDescription)")
                }
                self?.reload()
            }
        }
    }

    private func setMessage(_ text: String) {
        messageLabel.stringValue = text
        relayout()
    }

    // MARK: Layout

    override func height(forWidth width: CGFloat) -> CGFloat { plan(width: width, apply: false) }

    override func layout() {
        super.layout()
        _ = plan(width: bounds.width, apply: true)
    }

    private func plan(width: CGFloat, apply: Bool) -> CGFloat {
        var y = headerBlock(width: width, apply: apply)
        for label in [noteLabel, messageLabel, emptyLabel] {
            let height = AgentsLayout.height(of: label, width: width)
            if apply { label.frame = NSRect(x: 0, y: y, width: width, height: height) }
            y += height + (height > 0 ? 8 : 0)
        }
        for row in rows {
            let show = row.show.intrinsicContentSize, remove = row.remove.intrinsicContentSize
            let nameHeight = ceil(row.name.fittingSize.height), detailHeight = ceil(row.detail.fittingSize.height)
            let height = max(show.height, remove.height, nameHeight + 2 + detailHeight)
            if apply {
                row.remove.frame = NSRect(x: width - remove.width, y: y + (height - remove.height) / 2, width: remove.width, height: remove.height)
                row.show.frame = NSRect(x: row.remove.frame.minX - 8 - show.width, y: y + (height - show.height) / 2, width: show.width,
                                        height: show.height)
                let text = max(40, row.show.frame.minX - 10)
                let top = y + (height - nameHeight - 2 - detailHeight) / 2
                row.name.frame = NSRect(x: 0, y: top, width: text, height: nameHeight)
                row.detail.frame = NSRect(x: 0, y: top + nameHeight + 2, width: text, height: detailHeight)
                row.view.cover(NSRect(x: 0, y: y, width: width, height: height))
            }
            y += height + 10
        }
        return y
    }
}
