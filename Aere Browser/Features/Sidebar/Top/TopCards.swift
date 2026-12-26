//
//  TopCards.swift
//  Aere Browser
//
//  (Tabs on top) What hangs below the two lines: a folder's tabs, all the tabs, and the cards that stand in the sidebar's
//  column otherwise (other devices, now playing, an update). And the agents' column beside the page.
//

import AppKit
import SwiftUI

/// A folder's tabs, or everything that is open here with a field to look through it. Its rows are the sidebar's own.
final class TabsCard: OverlayCardView, SidebarOutpost {
    enum What: Equatable {
        case folder(UUID)
        case all
    }

    let what: What
    private(set) weak var homeSidebar: SidebarView?
    /// It left the window.
    var onGone: (() -> Void)?
    private let search = ScribbleFieldBox(identifier: "aere.top.tabsSearch", placeholder: "Search tabs")
    private let scroll = NSScrollView()
    private let list = FlippedView()
    private let empty = ScribbleLabels.body("Nothing here yet.", size: 12, swatch: .inkSecondary)
    private(set) var rows: [(entry: SidebarContent.PinnedRow, view: NSView)] = []
    private var headings: [(view: NSView, before: Int)] = []
    private var listHeight: CGFloat = 0
    /// The row the arrow keys are on.
    private var marked: Int?
    private let mark = ItemFocusMark(identifier: "aere.top.cardMark")
    private var showedOpen = false

    private static let inset: CGFloat = 10
    private static let step = TabRowView.height + 3

    init(_ what: What, of sidebar: SidebarView) {
        self.what = what
        homeSidebar = sidebar
        super.init(identifier: what == .all ? "aere.top.tabsCard" : "aere.top.folderCard", title: what == .all ? "All Tabs" : "Folder")
        titleLabel.isHidden = true
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = list
        search.isHidden = what != .all
        search.field.delegate = self
        empty.isHidden = true
        [search, scroll, empty].forEach(addSubview)
        onSubmit = { [weak self] in self?.openMarked() }
        reload()
        focus(what == .all ? search.field : self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Rows

    /// The Space's tabs, folders or names changed, or what is typed.
    func reload() {
        guard let sidebar = homeSidebar else { return }
        let query = search.field.stringValue.trimmingCharacters(in: .whitespaces)
        var parts: [(title: String?, entries: [SidebarContent.PinnedRow])] = []
        switch what {
        case .folder(let id):
            guard sidebar.row(for: id) != nil else { return DispatchQueue.main.async { [weak self] in self?.onCancel?() } }
            parts = [(nil, sidebar.folderRows?(id) ?? [])]
        case .all:
            let all = sidebar.allRows?() ?? (today: [], pinned: [])
            parts = [("Today", all.today), ("Pinned", all.pinned)]
        }
        if !query.isEmpty {
            parts = parts.map { ($0.title, $0.entries.filter { Self.matches($0, query) }.map { entry in
                var entry = entry
                entry.depth = 0
                return entry
            }) }
        }
        var old = Dictionary(rows.map { ($0.entry.id, $0.view) }, uniquingKeysWith: { first, _ in first })
        rows = []
        headings.forEach { $0.view.removeFromSuperview() }
        headings = []
        for part in parts where !part.entries.isEmpty {
            if let title = part.title {
                let heading = SectionHeaderView(title: title)
                list.addSubview(heading)
                headings.append((heading, rows.count))
            }
            for entry in part.entries {
                let view = row(for: entry, reusing: old.removeValue(forKey: entry.id), in: sidebar)
                if view.superview !== list { list.addSubview(view) }
                rows.append((entry, view))
            }
        }
        for view in old.values {
            (view as? TabRowView)?.invalidate()
            view.removeFromSuperview()
        }
        empty.isHidden = !rows.isEmpty
        empty.stringValue = query.isEmpty ? "Nothing here yet." : "No tab like that."
        layoutRows()
        if let marked, marked < rows.count { show(marked) } else { setMark(query.isEmpty || rows.isEmpty ? nil : 0) }
        needsLayout = true
        superview?.needsLayout = true
    }

    private static func matches(_ entry: SidebarContent.PinnedRow, _ query: String) -> Bool {
        let words: [String] = switch entry.kind {
        case .tab(let tab): [tab.state.displayTitle, tab.state.displayHost]
        case .easel(let name), .note(let name), .agentChat(let name): [name]
        case .learn: ["Learn Aere"]
        case .folder: []
        }
        return words.contains { $0.localizedStandardContains(query) }
    }

    private func row(for entry: SidebarContent.PinnedRow, reusing old: NSView?, in sidebar: SidebarView) -> NSView {
        let content = sidebar.content, isSelected = entry.id == content.selectedID
        func pressing(_ press: (() -> Void)?) -> () -> Void {
            { [weak self] in
                self?.onCancel?()
                press?()
            }
        }
        func glyph(_ row: GlyphItemRowView, name: String) -> NSView {
            row.configure(name: name, depth: entry.depth, isSelected: isSelected, isPinned: false)
            return row
        }
        let id = entry.id
        switch entry.kind {
        case .tab(let tab):
            let row = (old as? TabRowView).flatMap { $0.tab === tab ? $0 : nil } ?? sidebar.makeRow(for: tab)
            row.onSelect = pressing { [weak sidebar] in sidebar?.onSelectTab?(id) }
            row.depth = entry.depth
            row.homeURL = entry.homeURL
            row.isLiveUnread = entry.liveUnread
            row.isSelected = isSelected
            row.isInSplit = content.splitIDs.contains(id) && !isSelected
            return row
        case .folder(let name, let isExpanded):
            let row = old as? FolderRowView ?? sidebar.makeFolderRow(id)
            row.isVirtual = entry.isVirtual
            row.configure(name: name, isExpanded: isExpanded, depth: entry.depth, live: entry.live, detail: entry.detail)
            return row
        case .easel(let name):
            let row = old as? EaselRowView ?? sidebar.makeEaselRow(id)
            row.onSelect = pressing { [weak sidebar] in sidebar?.onSelectTab?(id) }
            return glyph(row, name: name)
        case .note(let name):
            let row = old as? NoteRowView ?? sidebar.makeNoteRow(id)
            row.onSelect = pressing { [weak sidebar] in sidebar?.onSelectTab?(id) }
            return glyph(row, name: name)
        case .agentChat(let name):
            let row = old as? AgentChatRowView ?? sidebar.makeAgentChatRow(id)
            row.onSelect = pressing { [weak sidebar] in sidebar?.onSelectTab?(id) }
            return glyph(row, name: name)
        case .learn:
            let row = old as? LearnRowView ?? sidebar.makeLearnRow(id)
            row.onSelect = pressing { [weak sidebar] in sidebar?.onSelectTab?(id) }
            return glyph(row, name: "Learn Aere")
        }
    }

    // MARK: Places

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let off = AereTheme.shadowOffset + 2
        let top = what == .all ? Self.inset + 40 : Self.inset
        return NSSize(width: min(300, maxWidth), height: min(480, top + max(30, listHeight) + Self.inset - 3 + off))
    }

    private func layoutRows() {
        let width = min(300, bounds.width > 0 ? bounds.width : 300) - AereTheme.shadowOffset - 2 - 2 * Self.inset
        var y: CGFloat = 0
        for (index, row) in rows.enumerated() {
            if let heading = headings.first(where: { $0.before == index })?.view {
                y += index == 0 ? 0 : 8
                heading.frame = NSRect(x: 2, y: y, width: width - 4, height: 24)
                y += 28
            }
            row.view.frame = NSRect(x: 0, y: y, width: width, height: TabRowView.height)
            y += Self.step
        }
        listHeight = y
        list.frame = NSRect(x: 0, y: 0, width: width, height: max(y, scroll.contentSize.height))
    }

    override func layout() {
        super.layout()
        let face = faceRect
        var top = face.minY + Self.inset
        if what == .all {
            search.frame = NSRect(x: face.minX + Self.inset, y: top, width: face.width - 2 * Self.inset, height: 32)
            top += 40
        }
        scroll.frame = NSRect(x: face.minX + Self.inset, y: top, width: face.width - 2 * Self.inset, height: max(0, face.maxY - Self.inset - top + 3))
        empty.frame = NSRect(x: face.minX + Self.inset + 4, y: top + 4, width: face.width - 2 * Self.inset - 8, height: 18)
        layoutRows()
        guard !showedOpen, scroll.frame.height > 0 else { return }
        showedOpen = true
        if let open = rows.first(where: { $0.entry.id == homeSidebar?.content.selectedID })?.view { open.scrollToVisible(open.bounds.insetBy(dx: 0, dy: -60)) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ScribbleCardPainter.drawCard(ctx, rect: faceRect, seed: AereTheme.seed(for: identifier?.rawValue ?? "tabs"),
                                     dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }

    // MARK: Keys

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 125: step(1)
        case 126: step(-1)
        case 36, 76, 49: openMarked()
        case 53: onCancel?()
        default: super.keyDown(with: event)
        }
    }

    override func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)): step(1)
        case #selector(NSResponder.moveUp(_:)): step(-1)
        default: return super.control(control, textView: textView, doCommandBy: commandSelector)
        }
        return true
    }

    func controlTextDidChange(_ obj: Notification) {
        marked = nil
        reload()
    }

    private func step(_ way: Int) {
        guard !rows.isEmpty else { return }
        let start = marked ?? rows.firstIndex { $0.entry.id == homeSidebar?.content.selectedID }
        setMark(min(max(0, start.map { $0 + way } ?? (way > 0 ? 0 : rows.count - 1)), rows.count - 1))
    }

    private func setMark(_ index: Int?) {
        marked = index
        if let index { show(index) } else { mark.removeFromSuperview() }
    }

    private func show(_ index: Int) {
        let view = rows[index].view
        mark.mark(view)
        view.scrollToVisible(view.bounds)
        NSAccessibility.post(element: view, notification: .focusedUIElementChanged)
    }

    private func openMarked() {
        guard let marked, rows.indices.contains(marked) else { return }
        _ = rows[marked].view.accessibilityPerformPress()
    }

    // MARK: A row dragged out of it

    /// The card gives way to what is under it while one of its rows is dragged.
    func stepAside() { (superview as? OverlayView)?.stepAside() }

    override func overlayDidDismiss() {
        rows.forEach { ($0.view as? TabRowView)?.invalidate() }
        onGone?()
        onGone = nil
    }
}

/// A view that has its place in the sidebar's column, in a card of its own.
final class PartCard: OverlayCardView {
    let part: NSView
    /// The part draws its own card.
    private let isBare: Bool
    private let height: (CGFloat) -> CGFloat
    private let scroll = NSScrollView()

    init(_ part: NSView, identifier: String, title: String, isBare: Bool, height: @escaping (CGFloat) -> CGFloat) {
        (self.part, self.isBare, self.height) = (part, isBare, height)
        super.init(identifier: identifier, title: title)
        titleLabel.isHidden = true
        if isBare {
            addSubview(part)
            return
        }
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = part
        addSubview(scroll)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var inset: CGFloat { isBare ? 0 : 12 }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let width = min(280, maxWidth)
        let around = isBare ? 0 : 2 * inset + AereTheme.shadowOffset + 2
        return NSSize(width: width, height: min(440, height(width - around) + around))
    }

    override func layout() {
        super.layout()
        // (Back in the sidebar already while the card fades.)
        guard part.isDescendant(of: self) else { return }
        if isBare { return part.frame = bounds }
        let room = faceRect.insetBy(dx: inset, dy: inset)
        scroll.frame = room
        part.frame = NSRect(x: 0, y: 0, width: room.width, height: max(room.height, height(room.width)))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !isBare, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ScribbleCardPainter.drawCard(ctx, rect: faceRect, seed: AereTheme.seed(for: identifier?.rawValue ?? "part"),
                                     dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }
}

/// (Tabs on top) The projects and chats in a column beside the page, while the Agents tab is open.
final class AgentsColumnView: ScribbleDrawnView, SidebarOutpost {
    weak var homeSidebar: SidebarView?
    private let scroll = NSScrollView()
    private let list = FlippedView()
    private weak var section: ProjectSectionView?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.top.agentsColumn", label: "Agents")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.horizontalScrollElasticity = .none
        scroll.documentView = list
        addSubview(scroll)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    func host(_ section: ProjectSectionView) {
        self.section = section
        list.addSubview(section)
        needsLayout = true
    }

    /// Its rows changed: what is in sight stays there.
    func contentDidChange() {
        guard let section, section.superview === list else { return }
        let scrolled = scroll.contentView.bounds.minY, cut = section.takeCutAbove()
        needsLayout = true
        layoutSubtreeIfNeeded()
        guard cut > 0 else { return }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, scrolled - cut), max(0, list.frame.height - scroll.contentView.bounds.height))))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    override func layout() {
        super.layout()
        // On the window's paper, as in the sidebar's column.
        scroll.frame = NSRect(x: 4, y: 4, width: max(0, bounds.width - 12), height: max(0, bounds.height - 4))
        guard let section, section.superview === list, scroll.frame.width > 0 else { return }
        let width = scroll.contentSize.width, height = section.layout(width: width)
        section.frame = NSRect(x: 0, y: 0, width: width, height: height)
        list.frame = NSRect(x: 0, y: 0, width: width, height: max(height + 8, scroll.contentSize.height))
        scroll.verticalScrollElasticity = height + 8 > scroll.contentSize.height + 1 ? .allowed : .none
    }
}
