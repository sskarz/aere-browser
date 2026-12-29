//
//  TerminalPanel.swift
//  Aere Browser
//
//  (Screen and terminal, 2026-12-29) Terminals side by side as tabs, dark in both looks: under a chat (`TerminalDrawer`), or as the page of
//  another Mac. It shows those of its chat or project, or all of that Mac's, whichever device opened them. What stands in the way of one
//  (no connection, a yes that is needed there) shows in its place.
//
//    `aere.terminal.panel`, `.tab.<n>`, `.tab.<n>.close`, `.new`, `.close` (puts the drawer away), `.words`, `.button`, `.closeConfirm`
//

import AereAgentKit
import AppKit
import Foundation

final class TerminalPanel: FlippedDrawnView {
    /// Which ones it shows, and where a new one starts.
    struct Scope: Equatable {
        /// The page they are on: each remembers which one was in front.
        var page: Page
        /// Nil: all there are.
        var chats: Set<UUID>?
        /// The chat whose folder a new one starts in; nil: the person's home.
        var chat: UUID?
        /// Its project: all of that one's are shown, and a new one starts in its folder while there is no chat.
        var project: UUID?
        func has(_ terminal: RemoteTerminal) -> Bool {
            guard let chats else { return true }
            return terminal.chat.map(chats.contains) == true || project != nil && terminal.project == project
        }
    }

    struct Page: Hashable {
        /// Nil: this Mac.
        var machine: UUID?
        /// A project, or a chat outside projects; nil: all of that machine's.
        var id: UUID?
    }

    private(set) var source: any TerminalSource
    private(set) var scope: Scope
    var onLink: ((URL) -> Void)?
    /// The × at the right; without it there is none.
    var onClose: (() -> Void)? { didSet { closeButton.isHidden = onClose == nil } }
    /// The last one was closed or ended.
    var onEmpty: (() -> Void)?
    var onNotice: ((String) -> Void)?
    /// Touch ID was asked for and not given.
    var onNotUnlocked: (() -> Void)?

    private let newButton = ScribbleIconButton(glyph: .plus, identifier: "aere.terminal.new", label: "New Terminal")
    private let closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.terminal.close", label: "Close Terminal")
    private(set) var tabs: [TerminalTabView] = []
    private(set) var screens: [UUID: TerminalScreenView] = [:]
    /// Opened here, and not listed by its Mac yet.
    private var pending: [RemoteTerminal] = []
    /// As its Mac listed those that are on a screen here: when one ends, the list says so before the terminal itself does.
    private var listed: [UUID: RemoteTerminal] = [:]
    /// Ended as soon as they began: what they wrote says why, so it stays to be read.
    private var kept: [RemoteTerminal] = []
    /// Being closed: out of the row at once.
    private var closing: Set<UUID> = []
    private(set) var selected: UUID?
    /// The one that was in front, for each page.
    private var fronts: [Page: UUID] = [:]

    // What shows instead of a terminal.
    private let words = SettingsText.wrapping(ScribbleLabels.body("", size: 13.5, swatch: .inkSecondary))
    private let trail = ArtifactTrailView(showsPen: false)
    let button = ScribbleNSButton(frame: .zero)
    private var obstacle: TerminalObstacle?
    private var isAsking = false, isUnlocking = false
    /// It asks for a yes there by itself once, when the person opened it.
    private var asksByItself = false
    /// A new one is wanted as soon as nothing is in the way.
    private var wantsNew = false
    /// The one in front gets the keyboard once it is there.
    private var wantsKeyboard = false
    /// False: the page is away, and nothing is taken up meanwhile.
    private(set) var isActive = true
    private var observers: [NSObjectProtocol] = []

    static let barHeight: CGFloat = 40

    init(_ source: any TerminalSource, scope: Scope) {
        self.source = source
        self.scope = scope
        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
        ScribbleLabels.identify(self, "aere.terminal.panel", label: "Terminal")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        ScribbleLabels.identify(words, "aere.terminal.words")
        words.alignment = .center
        newButton.toolTip = "New terminal"
        newButton.target = self
        newButton.action = #selector(newPressed)
        closeButton.isHidden = true
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        button.style = .primary
        button.target = self
        button.action = #selector(buttonPressed)
        ScribbleLabels.identify(button, "aere.terminal.button")
        [newButton, closeButton, words, trail, button].forEach(addSubview)
        observers = [MacTerminals.didChange, RemoteMachines.didChange].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if self?.isActive == true { self?.refresh() } }
            }
        }
        refresh()
    }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: What it shows

    /// Another chat's.
    func show(_ new: any TerminalSource, scope newScope: Scope) {
        isActive = true
        guard new !== source || newScope != scope else { return refresh() }
        if new !== source {
            dropScreens()
            (pending, kept, closing, listed) = ([], [], [], [:])
        } else if newScope.chats != scope.chats {
            pending.removeAll { !newScope.has($0) }
            kept.removeAll { !newScope.has($0) }
        }
        if new !== source || newScope.page != scope.page {
            selected = fronts[newScope.page]
            (wantsNew, wantsKeyboard, asksByItself) = (false, false, false)
        }
        source = new
        scope = newScope
        refresh()
    }

    /// Terminals there are, those just opened last.
    private var shown: [RemoteTerminal] {
        var all = source.terminals.filter { scope.has($0) && !closing.contains($0.id) }
        // One that ended, and its screen hasn't heard yet what it wrote last and that it is over.
        let ending = source.obstacle != nil ? [] : screens.compactMap { id, screen in screen.reader.isOn && !screen.reader.hasExited ? listed[id] : nil }.filter { scope.has($0) && !closing.contains($0.id) }
        var ids = Set(all.map(\.id))
        for more in [ending.sorted { $0.began < $1.began }, kept, pending] { all += more.filter { ids.insert($0.id).inserted } }
        return all
    }

    /// Something changed: its Mac's list, the line to it, what it may.
    func refresh() {
        let there = Set(source.terminals.map(\.id))
        for item in pending where there.contains(item.id) { screens[item.id]?.isListed() }
        for terminal in source.terminals { listed[terminal.id] = terminal }
        listed = listed.filter { there.contains($0.key) || screens[$0.key] != nil }
        pending.removeAll { there.contains($0.id) }
        closing.formIntersection(there)
        let obstacle = source.obstacle
        if obstacle != self.obstacle {
            // A question that was answered, or one that starts over.
            if case .asks(_, true, _) = obstacle { isAsking = false }
            self.obstacle = obstacle
        }
        switch obstacle {
        case .asks(_, false, false): if asksByItself { ask() }
        // From now on only the person asks again.
        case .asks(_, _, true): asksByItself = false
        case nil:
            asksByItself = false
            screens.values.forEach { $0.takeUp() }
            // The line was gone before that Mac heard it.
            for id in closing where !isBeingClosed(id) { sayClose(id) }
        default: break
        }
        refreshTabs()
        if obstacle == nil, wantsNew {
            wantsNew = false
            if tabs.isEmpty { return openNew() }
        }
        select(selected.flatMap { id in tabs.contains { $0.id == id } ? id : nil } ?? tabs.last?.id, takesKeyboard: false)
        // It had the keyboard before something came in the way, and nobody took it meanwhile.
        if obstacle == nil, wantsKeyboard, let selected, let screen = screens[selected], let window, window.firstResponder === window {
            wantsKeyboard = false
            screen.focus()
        }
        refreshWords()
    }

    private func refreshTabs() {
        let shown = shown, titles = TerminalInk.titles(shown)
        // One that is gone there.
        for (id, screen) in screens where !shown.contains(where: { $0.id == id }) {
            screen.removeFromSuperview()
            screens[id] = nil
        }
        guard shown.map(\.id) == tabs.map(\.id) else {
            let old = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            tabs.filter { tab in !shown.contains { $0.id == tab.id } }.forEach { $0.removeFromSuperview() }
            let isFirst = tabs.isEmpty
            tabs = shown.enumerated().map { index, terminal in
                let tab = old[terminal.id] ?? makeTab(terminal.id, comesIn: !isFirst)
                tab.name(index)
                return tab
            }
            for (tab, terminal) in zip(tabs, shown) { tab.show(titles[terminal.id] ?? terminal.name, terminal) }
            return needsLayout = true
        }
        for (tab, terminal) in zip(tabs, shown) where tab.show(titles[terminal.id] ?? terminal.name, terminal) { needsLayout = true }
    }

    private func makeTab(_ id: UUID, comesIn: Bool) -> TerminalTabView {
        let tab = TerminalTabView(id)
        tab.onPress = { [weak self] in self?.select(id, takesKeyboard: true) }
        tab.onClose = { [weak self] in self?.close(id) }
        addSubview(tab)
        if comesIn { InkSettleFade.comeIn(tab) }
        return tab
    }

    private func select(_ id: UUID?, takesKeyboard: Bool) {
        let hadKeyboard = hasKeyboard
        selected = id
        if let id { fronts[scope.page] = id }
        // Hidden, its screen would hand the keyboard to whatever is next, the chat's box for one.
        if hadKeyboard, id == nil || obstacle != nil { window?.makeFirstResponder(nil) }
        for tab in tabs { tab.isSelected = tab.id == id }
        if let id, screens[id] == nil, obstacle == nil, bounds.width > 0 { screens[id] = makeScreen(id) }
        for (key, screen) in screens { screen.isHidden = key != id || obstacle != nil }
        refreshWords()
        guard takesKeyboard || hadKeyboard else { return }
        if let id, obstacle == nil, let screen = screens[id] { screen.focus() } else { wantsKeyboard = true }
    }

    private func makeScreen(_ id: UUID) -> TerminalScreenView {
        let item = pending.first { $0.id == id }
        let screen = TerminalScreenView(id, source: source, chat: item?.chat, project: item?.project, isKnown: item == nil, frame: content)
        screen.onLink = { [weak self] url in self?.onLink?(url) }
        screen.onExit = { [weak self] atOnce in self?.ended(id, atOnce: atOnce) }
        screen.onGone = { [weak self] in self?.gone(id) }
        screen.onRefused = { [weak self] problem in
            self?.onNotice?(problem.text)
            self?.gone(id)
        }
        addSubview(screen, positioned: .below, relativeTo: words)
        return screen
    }

    /// Nobody looks any more. The terminals go on.
    private func dropScreens() {
        screens.values.forEach { $0.removeFromSuperview() }
        screens = [:]
    }

    /// The page is away: what is on its way here stops, and another Mac's asks for Touch ID again.
    func leave() {
        isActive = false
        dropScreens()
        (wantsNew, wantsKeyboard, asksByItself) = (false, false, false)
        isAsking = false
        source.lock()
        obstacle = source.obstacle
    }

    // MARK: Opening and closing

    /// The person wants a terminal: the one that is there, or a new one. Asks for what is needed before.
    func comeUp() {
        (isActive, asksByItself, wantsNew, wantsKeyboard) = (true, true, true, true)
        refresh()
        if case .locked = obstacle { unlock() } else { focus() }
    }

    func openNew() {
        guard obstacle == nil else { return comeUp() }
        guard !pending.contains(where: { screens[$0.id] == nil }) else { return }
        let id = UUID()
        pending.append(RemoteTerminal(id: id, name: "Terminal", folder: "", chat: scope.chat, project: scope.project))
        refreshTabs()
        layoutSubtreeIfNeeded()
        select(id, takesKeyboard: true)
    }

    /// The person closed a tab: what runs in it ends, after a question where something does.
    func close(_ id: UUID) {
        guard let terminal = shown.first(where: { $0.id == id }) else { return }
        guard terminal.isBusy, let tab = tabs.first(where: { $0.id == id }) else { return end(id) }
        ItemDeleteConfirm.ask("End \(terminal.name)? It is running in this terminal.", identifier: "aere.terminal.closeConfirm", deleteTitle: "End", at: tab) { [weak self] in self?.end(id) }
    }

    /// The one in front; false: there is none.
    func closeSelected() -> Bool {
        guard let selected else { return false }
        close(selected)
        return true
    }

    private func end(_ id: UUID) {
        if source.terminals.contains(where: { $0.id == id }) { closing.insert(id) }
        if let screen = screens[id], screen.reader.isOn {
            // What it still says is nobody's any more.
            (screen.onExit, screen.onGone, screen.onRefused) = (nil, nil, nil)
            screen.close()
            // (Its stream goes only after that word.)
            leaving.append(screen)
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in MainActor.assumeIsolated { self?.leaving.removeAll { $0 === screen } } }
        } else if obstacle == nil { sayClose(id) }
        gone(id)
    }
    private var leaving: [TerminalScreenView] = [], closers: [(id: UUID, reader: RemoteTerminalReader)] = []

    /// Its Mac is on it: that word is on its way, and the line is there.
    private func isBeingClosed(_ id: UUID) -> Bool {
        leaving.contains { $0.id == id && $0.reader.isOn } || closers.contains { $0.id == id && $0.reader.isOn }
    }

    /// Without a screen.
    private func sayClose(_ id: UUID) {
        guard let end = source.open(RemoteTerminalOpening(terminal: id, isKnown: true, size: RemoteTerminalSize(80, 24))) else { return }
        let reader = RemoteTerminalReader()
        reader.take(up: end)
        reader.close()
        closers.append((id, reader))
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in MainActor.assumeIsolated {
            reader.leave()
            self?.closers.removeAll { $0.reader === reader }
        } }
    }

    private func ended(_ id: UUID, atOnce: Bool) {
        if atOnce, !closing.contains(id) {
            // Its own words stay: "command not found", a start-up file that ends the shell.
            pending.removeAll { $0.id == id }
            if !kept.contains(where: { $0.id == id }) {
                kept.append(listed[id] ?? RemoteTerminal(id: id, name: "Terminal", folder: "", chat: scope.chat, project: scope.project))
            }
            return refresh()
        }
        gone(id)
    }

    /// It is over. The next one comes in front.
    private func gone(_ id: UUID) {
        let place = tabs.firstIndex { $0.id == id }
        let wasSelected = selected == id
        pending.removeAll { $0.id == id }
        kept.removeAll { $0.id == id }
        // (Its Mac's list says so a moment later.)
        if source.terminals.contains(where: { $0.id == id }) { closing.insert(id) }
        let hadKeyboard = hasKeyboard
        refreshTabs()
        if wasSelected, let place { select(tabs.isEmpty ? nil : tabs[min(place, tabs.count - 1)].id, takesKeyboard: hadKeyboard) }
        refreshWords()
        if tabs.isEmpty, place != nil { onEmpty?() }
    }

    @objc private func newPressed() { openNew() }
    @objc private func closePressed() { onClose?() }

    // MARK: What stands in the way

    private func unlock() {
        guard !isUnlocking else { return }
        isUnlocking = true
        refreshWords()
        let asked = source
        Task { @MainActor [weak self] in
            let isOpen = await asked.unlock()
            guard let self, self.source === asked else {
                // The page went on to something else meanwhile.
                if isOpen { asked.lock() }
                self?.isUnlocking = false
                self?.refresh()
                return
            }
            self.isUnlocking = false
            guard self.window != nil, self.isActive else {
                if isOpen { asked.lock() }
                return
            }
            self.refresh()
            if !isOpen { self.onNotUnlocked?() }
        }
    }

    private func ask() {
        guard !isAsking else { return }
        asksByItself = false
        isAsking = true
        refreshWords()
        source.ask { [weak self] problem in
            guard let self else { return }
            self.isAsking = false
            if let problem { self.onNotice?(problem) }
            self.refreshWords()
        }
    }

    @objc private func buttonPressed() {
        switch obstacle {
        case .locked: unlock()
        case .asks: ask()
        case nil: openNew()
        default: break
        }
    }

    private func refreshWords() {
        var text = "", title: String?, isWorking = false
        switch obstacle {
        case .connecting(let words): (text, isWorking) = (words, true)
        case .away(let words), .cannot(let words): text = words
        case .locked: title = isUnlocking ? nil : "Unlock"
        case .asks(let name, let isAsked, let saidNo):
            if isAsked || isAsking { (text, isWorking) = ("Allow it on \(name).", true) } else {
                text = saidNo ? "It wasn\u{2019}t allowed on \(name)." : ""
                title = saidNo ? "Ask Again" : "Ask \(name)"
            }
        case nil: if tabs.isEmpty { title = "New Terminal" }
        }
        words.stringValue = text
        words.isHidden = text.isEmpty
        trail.isHidden = !isWorking
        button.isHidden = title == nil
        if let title {
            button.title = title
            button.setAccessibilityLabel(title)
        }
        newButton.isHidden = obstacle != nil
        tabs.forEach { $0.isHidden = obstacle != nil }
        needsLayout = true
    }

    // MARK: Keys

    var hasKeyboard: Bool { screens.values.contains { $0.hasKeyboard } }
    func focus() { if let selected, obstacle == nil { screens[selected]?.focus() } }

    // MARK: Layout

    private var content: NSRect { NSRect(x: 0, y: Self.barHeight, width: bounds.width, height: max(0, bounds.height - Self.barHeight)) }

    override func layout() {
        super.layout()
        let middle = Self.barHeight / 2, right = closeButton.isHidden ? bounds.width - 8 : bounds.width - 40
        closeButton.frame = NSRect(x: bounds.width - 36, y: middle - 14, width: 28, height: 28)
        // Tabs get narrower together before one goes out of sight.
        let room = max(0, right - 10 - 34), wanted = tabs.map(\.preferredWidth), all = wanted.reduce(0, +) + CGFloat(max(0, tabs.count - 1)) * 4
        let most = tabs.isEmpty || all <= room ? CGFloat.greatestFiniteMagnitude : max(44, (room - CGFloat(tabs.count - 1) * 4) / CGFloat(tabs.count))
        var x: CGFloat = 10
        for (tab, width) in zip(tabs, wanted) {
            tab.frame = NSRect(x: x, y: middle - 15, width: min(width, most), height: 30)
            x += min(width, most) + 4
        }
        newButton.frame = NSRect(x: min(x, right - 30), y: middle - 14, width: 28, height: 28)
        for screen in screens.values { screen.frame = content }
        if let selected, screens[selected] == nil, obstacle == nil, bounds.width > 0, bounds.height > Self.barHeight + 40 {
            let takesKeyboard = wantsKeyboard
            wantsKeyboard = false
            select(selected, takesKeyboard: takesKeyboard)
        }
        let width = min(420, max(80, bounds.width - 48)), height = words.isHidden ? 0 : SettingsText.height(words, width)
        let size = button.isHidden ? .zero : button.intrinsicContentSize, loop: CGFloat = trail.isHidden ? 0 : 26
        let gaps: CGFloat = (height > 0 && size.height > 0 ? 14 : 0) + (loop > 0 && height > 0 ? 12 : 0)
        var y = content.minY + max(0, (content.height - height - size.height - loop - gaps) / 2 - 10)
        if loop > 0 {
            trail.frame = NSRect(x: (bounds.width - 92) / 2, y: y, width: 92, height: loop)
            y += loop + 12
        }
        if height > 0 {
            words.frame = NSRect(x: (bounds.width - width) / 2, y: y, width: width, height: height)
            y += height + 14
        }
        if !button.isHidden { button.frame = NSRect(x: ((bounds.width - size.width) / 2).rounded(), y: y, width: size.width, height: size.height) }
    }

    override func draw(_ dirtyRect: NSRect) {
        TerminalScreenView.color(TerminalInk.paper).setFill()
        bounds.fill()
    }
}

/// One terminal's name in the row over it.
final class TerminalTabView: FlippedDrawnView {
    let id: UUID
    var onPress: (() -> Void)?
    var onClose: (() -> Void)?
    private let label = ScribbleLabels.body("", size: 13)
    let closeButton = ScribbleIconButton(glyph: .close, identifier: "aere.terminal.tab.close", label: "Close")
    private var trackingArea: NSTrackingArea?
    private var isHovering = false { didSet { if isHovering != oldValue { refresh() } } }
    var isSelected = false { didSet { if isSelected != oldValue { refresh() } } }

    init(_ id: UUID) {
        self.id = id
        super.init(frame: .zero)
        label.lineBreakMode = .byTruncatingMiddle
        label.setAccessibilityElement(false)
        closeButton.target = self
        closeButton.action = #selector(closePressed)
        [label, closeButton].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func name(_ index: Int) {
        ScribbleLabels.identify(self, "aere.terminal.tab.\(index)", label: label.stringValue)
        ScribbleLabels.identify(closeButton, "aere.terminal.tab.\(index).close", label: "Close \(label.stringValue)")
    }

    /// True: it has another width now.
    @discardableResult
    func show(_ title: String, _ terminal: RemoteTerminal) -> Bool {
        toolTip = [terminal.name, terminal.folder].filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
        guard label.stringValue != title else { return false }
        label.stringValue = title
        setAccessibilityLabel(title)
        closeButton.setAccessibilityLabel("Close \(title)")
        return true
    }

    private func refresh() {
        label.textColor = TerminalScreenView.color(isSelected ? TerminalInk.ink : TerminalInk.quiet)
        closeButton.isHidden = !(isHovering || isSelected)
        setAccessibilitySelected(isSelected)
        needsDisplay = true
        needsLayout = true
    }

    var preferredWidth: CGFloat { min(220, ceil(label.attributedStringValue.size().width) + 4 + 33 + 28) }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else { return nil }
        return !closeButton.isHidden && closeButton.frame.contains(convert(point, from: superview)) ? closeButton : self
    }
    override func mouseDown(with event: NSEvent) { onPress?() }
    override func accessibilityPerformPress() -> Bool { onPress?(); return true }
    @objc private func closePressed() { onClose?() }
    /// The middle button closes, as on a page's tab.
    override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { onClose?() } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingArea.map(removeTrackingArea)
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }
    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func layout() {
        super.layout()
        closeButton.frame = NSRect(x: bounds.width - 27, y: 3, width: 24, height: 24)
        label.frame = NSRect(x: 31, y: (bounds.height - 17) / 2, width: max(0, bounds.width - 31 - (closeButton.isHidden ? 8 : 28)), height: 17)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if isSelected || isHovering {
            ctx.addPath(CGPath(roundedRect: bounds, cornerWidth: 8, cornerHeight: 8, transform: nil))
            ctx.setFillColor(TerminalScreenView.color(TerminalInk.raised).withAlphaComponent(isSelected ? 1 : 0.6).cgColor)
            ctx.fillPath()
        }
        ctx.addPath(ScribbleGlyph.terminal.path(in: CGRect(x: 9, y: (bounds.height - 15) / 2, width: 15, height: 15), seed: 7))
        ctx.setStrokeColor(TerminalScreenView.color(isSelected ? TerminalInk.ink : TerminalInk.quiet).cgColor)
        ctx.setLineWidth(1.4)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}

/// Something small that is new fades in where it stands.
@MainActor
enum InkSettleFade {
    static func comeIn(_ view: NSView) {
        guard !AereTheme.reduceMotion, view.window != nil else { return }
        view.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = InkSettle.T.fadeIn
            view.animator().alphaValue = 1
        }
    }
}
