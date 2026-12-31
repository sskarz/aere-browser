//
//  RemoteFolderSheet.swift
//  Aere Browser
//
//  (Your Machines, simpler, 2026-12-23) Picking a folder of another machine: what macOS' own panel does for this Mac's folders.
//  `RemoteFolderChoice` is the short list in the New project sheet (those used there last), `RemoteFolderSheet` looks through all of
//  them. Both look again by themselves when a connection that dropped is back.
//
//    `aere.folders`, `.crumb.<n>` (the way there), `.row.<n>`, `.new`, `.use`, `.cancel`, `.problem`
//    `aere.projectSheet.remoteFolder.<n>`, `.remoteFolder.other`, `.remoteFolder.none`
//

import AereAgentKit
import AppKit

/// A folder of another machine. A click picks it, a double-click (or its arrow) opens it.
final class RemoteFolderRow: KeyedItemView {
    let folder: RemoteFolders.Folder
    var onPick: (() -> Void)?
    var isChosen = false {
        didSet {
            setAccessibilityValue(isChosen ? "chosen" : "")
            if isChosen != oldValue { needsDisplay = true }
        }
    }
    private let name = ScribbleLabels.body("", size: 13.5, swatch: .ink, weight: .medium)
    private let note = ScribbleLabels.body("", size: 11.5)
    private let opens: Bool
    private var isHovering = false { didSet { if isHovering != oldValue { needsDisplay = true } } }
    static let height: CGFloat = 42

    /// `opens`: there may be more in it to look at.
    init(_ folder: RemoteFolders.Folder, note text: String, opens: Bool, identifier: String) {
        self.folder = folder
        self.opens = opens
        super.init(itemID: folder.path, kind: "folder")
        name.stringValue = folder.name
        note.stringValue = text
        for label in [name, note] {
            label.lineBreakMode = .byTruncatingMiddle
            label.setAccessibilityElement(false)
            addSubview(label)
        }
        ScribbleLabels.identify(self, identifier, label: folder.name)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        toolTip = folder.path
        onSpace = { [weak self] in self?.onPick?() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && frame.contains(point) ? self : nil }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 1 {
            if opens, convert(event.locationInWindow, from: nil).x > bounds.width - 34 { onOpen?() } else { onPick?() }
        }
        super.mouseDown(with: event)
    }
    override func becomeFirstResponder() -> Bool {
        // ↑ ↓ pick as they go.
        onPick?()
        return super.becomeFirstResponder()
    }
    override func accessibilityPerformPress() -> Bool { onPick?(); return true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func layout() {
        super.layout()
        let room = max(0, bounds.width - 42 - (opens ? 34 : 10)), hasNote = !note.stringValue.isEmpty
        name.frame = NSRect(x: 42, y: hasNote ? 4 : 12, width: room, height: 18)
        note.isHidden = !hasNote
        note.frame = NSRect(x: 42, y: 22, width: room, height: 15)
    }

    override func draw(_ dirtyRect: NSRect) {
        let faceRect = bounds.insetBy(dx: 1, dy: 1)
        guard ScribblePen.isFiniteRect(faceRect), let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let face = CGPath(roundedRect: faceRect, cornerWidth: 8, cornerHeight: 8, transform: nil)
        if isChosen || isHovering { ScribbleFlat.fill(ctx, face, .rowPicked, dark: dark) }
        if isChosen { ScribbleFlat.stroke(ctx, face, .ink, width: AereTheme.line, dark: dark) }
        let y = bounds.midY
        let shape = CGMutablePath()
        shape.addLines(between: [CGPoint(x: 13, y: y - 7), CGPoint(x: 20, y: y - 7), CGPoint(x: 22.5, y: y - 4), CGPoint(x: 32, y: y - 4), CGPoint(x: 32, y: y + 8), CGPoint(x: 13, y: y + 8)])
        shape.closeSubpath()
        ScribbleFlat.fill(ctx, shape, .pictureHighlight, dark: dark)
        ScribbleFlat.stroke(ctx, shape, .ink, width: 1.4, dark: dark)
        guard opens else { return }
        let arrow = CGMutablePath()
        arrow.addLines(between: [CGPoint(x: bounds.width - 21, y: y - 4.5), CGPoint(x: bounds.width - 16.5, y: y), CGPoint(x: bounds.width - 21, y: y + 4.5)])
        ScribbleFlat.stroke(ctx, arrow, .inkSecondary, width: 1.6, dark: dark)
    }
}

/// What both lists ask that machine, and what it said.
@MainActor
final class RemoteFolderLooker {
    let machine: UUID
    private(set) var folders: RemoteFolders?
    /// Why there is nothing to show.
    private(set) var problem: String?
    private(set) var isLooking = false
    /// That machine's home folder, once it is known.
    private(set) var home: String?
    /// What is looked at (nil: where to begin).
    private(set) var path: String?
    var onChange: (() -> Void)?
    private var asked = 0
    private var observer: NSObjectProtocol?

    init(machine: UUID) {
        self.machine = machine
        observer = NotificationCenter.default.addObserver(forName: RemoteMachines.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // It is back: what couldn't be read then can be now.
                guard let self, self.isWaitingForLine, self.link?.isOn == true else { return }
                self.look(self.path)
            }
        }
    }

    isolated deinit { observer.map(NotificationCenter.default.removeObserver) }

    private var link: RemoteMachineLink? { RemoteMachines.shared.link(machine) }
    private var isWaitingForLine = false

    func look(_ path: String?) {
        asked += 1
        let mine = asked
        self.path = path
        guard let link, link.isOn else { return end(.failure(.lost), mine) }
        isLooking = true
        isWaitingForLine = false
        onChange?()
        link.folders(path) { [weak self] answer in self?.end(answer, mine) }
    }

    /// Only the last one that was asked for counts.
    private func end(_ answer: Result<RemoteFolders, RemoteTrouble>, _ mine: Int) {
        guard mine == asked else { return }
        isLooking = false
        problem = nil
        switch answer {
        case .success(let new):
            if path == nil { home = new.path }
            folders = new
            problem = new.problem
        case .failure(let trouble):
            let name = link?.name ?? "That machine"
            isWaitingForLine = link?.isOn != true
            if case .unreachable = trouble, link?.isOn == true {
                problem = "\(name) took too long to answer."
            } else if let place = RemoteMachines.shared.machine(machine).map(RemotePlaces.place), let why = place.problem {
                problem = why
            } else {
                problem = "The connection to \(name) dropped. Aere is connecting again."
            }
        }
        onChange?()
    }

    func short(_ path: String) -> String { home.map { RemoteFolderLook.short(path, home: $0) } ?? path }

    /// "~/code · Git".
    func note(_ folder: RemoteFolders.Folder, showsPlace: Bool) -> String {
        [showsPlace ? short((folder.path as NSString).deletingLastPathComponent) : "", folder.isGit == true ? "Git" : ""].filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
    }
}

/// The folders used on that machine last, one to pick, and the way to all others.
final class RemoteFolderChoice: FlippedView {
    let looker: RemoteFolderLooker
    /// Nil: none.
    private(set) var picked: RemoteFolders.Folder?
    var onPick: ((RemoteFolders.Folder?) -> Void)?
    /// Its height changed.
    var onResize: (() -> Void)?
    private(set) var rows: [RemoteFolderRow] = []
    private let list = KeyedItemList(markIdentifier: "aere.projectSheet.remoteFolder.focusMark")
    private let words = SettingsText.wrapping(ScribbleLabels.body("", size: 12.5))
    private let spinner = AgentPaneSpinnerView(frame: NSRect(x: 0, y: 0, width: 16, height: 16))
    let otherButton: ScribbleNSButton
    /// One that was found by looking through all folders, in front.
    private var added: RemoteFolders.Folder?
    static let shownRows = 4

    init(machine: UUID, prefix: String = "aere.projectSheet") {
        looker = RemoteFolderLooker(machine: machine)
        otherButton = .flat("Choose Another Folder\u{2026}", identifier: prefix + ".remoteFolder.other", target: nil, action: nil)
        super.init(frame: .zero)
        ScribbleLabels.identify(self, prefix + ".remoteFolders", label: "Folders")
        ScribbleLabels.identify(words, prefix + ".remoteFolder.words")
        otherButton.target = self
        otherButton.action = #selector(otherPressed)
        [words, spinner, otherButton].forEach(addSubview)
        looker.onChange = { [weak self] in self?.refresh() }
        self.prefix = prefix
        looker.look(nil)
        refresh()
    }
    private var prefix = ""

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func refresh() {
        var folders = looker.folders?.recent ?? []
        if let added { folders.removeAll { $0.path == added.path }; folders.insert(added, at: 0) }
        let shown = Array(folders.prefix(Self.shownRows))
        if shown != rows.map(\.folder) {
            list.update {
                rows.forEach { $0.removeFromSuperview() }
                rows = shown.enumerated().map { index, folder in
                    let row = RemoteFolderRow(folder, note: looker.note(folder, showsPlace: true), opens: false, identifier: "\(prefix).remoteFolder.\(index)")
                    row.onPick = { [weak self] in self?.pick(folder) }
                    addSubview(row)
                    return row
                }
                return rows
            }
        }
        rows.forEach { $0.isChosen = $0.folder.path == picked?.path }
        otherButton.title = rows.isEmpty ? "Choose a Folder\u{2026}" : "Choose Another Folder\u{2026}"
        spinner.isHidden = !looker.isLooking || !rows.isEmpty
        words.stringValue = looker.isLooking && rows.isEmpty ? "Looking at its folders\u{2026}" : looker.problem ?? ""
        words.isHidden = words.stringValue.isEmpty
        needsLayout = true
        onResize?()
    }

    func pick(_ folder: RemoteFolders.Folder?) {
        guard folder?.path != picked?.path else { return }
        picked = folder
        rows.forEach { $0.isChosen = $0.folder.path == folder?.path }
        onPick?(folder)
    }

    /// Puts `folder` in front and picks it.
    func add(_ folder: RemoteFolders.Folder) {
        added = folder
        picked = nil
        refresh()
        pick(folder)
    }

    @objc private func otherPressed() {
        guard let window else { return }
        RemoteFolderSheet.show(for: looker.machine, in: window) { [weak self] folder in self?.add(folder) }
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        var y: CGFloat = CGFloat(rows.count) * RemoteFolderRow.height
        if !words.isHidden { y += SettingsText.height(words, width - (spinner.isHidden ? 0 : 24)) + 10 }
        return y + (y > 0 ? 6 : 0) + 28
    }

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for row in rows {
            row.frame = NSRect(x: 0, y: y, width: bounds.width, height: RemoteFolderRow.height)
            y += RemoteFolderRow.height
        }
        if !words.isHidden {
            let x: CGFloat = spinner.isHidden ? 0 : 24, height = SettingsText.height(words, bounds.width - x)
            spinner.frame = NSRect(x: 0, y: y + 5, width: 16, height: 16)
            words.frame = NSRect(x: x, y: y + 4, width: bounds.width - x, height: height)
            y += height + 10
        }
        otherButton.frame = NSRect(x: 0, y: y + (y > 0 ? 6 : 0), width: ceil(otherButton.intrinsicContentSize.width), height: 28)
    }
}

/// "Folders on Mac mini": all of them, one level at a time.
final class RemoteFolderSheet: FlippedDrawnView {
    let looker: RemoteFolderLooker
    private let icon: RemoteMachineIconView
    private let title: NSTextField
    private(set) var crumbs: [ProjectTextLinkButton] = []
    private var arrows: [NSTextField] = []
    private let scroll = NSScrollView()
    private let document = FlippedView()
    private(set) var rows: [RemoteFolderRow] = []
    private let list = KeyedItemList(markIdentifier: "aere.folders.focusMark")
    private let words = SettingsText.wrapping(ScribbleLabels.body("", size: 13))
    private let spinner = AgentPaneSpinnerView(frame: NSRect(x: 0, y: 0, width: 18, height: 18))
    private(set) var newButton: ScribbleNSButton!
    private(set) var cancelButton: ScribbleNSButton!
    private(set) var useButton: ScribbleNSButton!
    private(set) var picked: RemoteFolders.Folder?
    private var done: ((RemoteFolders.Folder?) -> Void)?
    /// Picked once it is in the list: it was just made.
    private var wanted: String?
    static let size = NSSize(width: 520, height: 500)
    /// (Tests) The one that is open.
    private(set) static weak var shown: RemoteFolderSheet?

    static func show(for machine: UUID, in window: NSWindow, at path: String? = nil, picked: @escaping (RemoteFolders.Folder) -> Void) {
        guard let there = RemoteMachines.shared.machine(machine), window.attachedSheet == nil else { return }
        let sheet = RemoteFolderSheet(there)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .docModalWindow], backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.contentView = sheet
        sheet.done = { [weak window, weak panel] folder in
            if let panel { window?.endSheet(panel) }
            if let folder { picked(folder) }
        }
        shown = sheet
        window.beginSheet(panel)
        // Its home folder first, so that places have their short names.
        sheet.looker.look(nil)
        if let path { sheet.looker.look(path) }
    }

    init(_ machine: RemoteMachine) {
        looker = RemoteFolderLooker(machine: machine.id)
        icon = RemoteMachineIconView(machine.shownKind, width: 46)
        title = ScribbleLabels.body("Folders on \(machine.name)", size: 19, swatch: .ink, weight: .bold)
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        ScribbleLabels.identify(self, "aere.folders", label: title.stringValue)
        ScribbleLabels.identify(words, "aere.folders.problem")
        title.lineBreakMode = .byTruncatingTail
        words.alignment = .center
        newButton = .flat("New Folder\u{2026}", identifier: "aere.folders.new", target: self, action: #selector(newPressed))
        cancelButton = .flat("Cancel", identifier: "aere.folders.cancel", target: self, action: #selector(cancelPressed))
        cancelButton.keyEquivalent = "\u{1b}"
        useButton = .flat("Use", identifier: "aere.folders.use", style: .primary, target: self, action: #selector(usePressed))
        useButton.keyEquivalent = "\r"
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = document
        [icon, title, scroll, words, spinner, newButton, cancelButton, useButton].forEach(addSubview)
        list.onEscape = { [weak self] in self?.cancelPressed() }
        looker.onChange = { [weak self] in self?.refresh() }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: What it shows

    private var place: String? { looker.folders?.path }

    private func refresh() {
        let now = looker.folders, folders = looker.problem == nil ? now?.folders ?? [] : []
        if folders != rows.map(\.folder) {
            let hadKeyboard = list.focusedItem != nil
            list.update {
                rows.forEach { $0.removeFromSuperview() }
                rows = folders.enumerated().map { index, folder in
                    let row = RemoteFolderRow(folder, note: looker.note(folder, showsPlace: false), opens: true, identifier: "aere.folders.row.\(index)")
                    row.onPick = { [weak self] in self?.pick(folder) }
                    row.onOpen = { [weak self] in self?.open(folder.path) }
                    document.addSubview(row)
                    return row
                }
                return rows
            }
            picked = nil
            scroll.contentView.scroll(to: .zero)
            if hadKeyboard, let first = rows.first { window?.makeFirstResponder(first) }
        }
        if let wanted, let made = folders.first(where: { $0.path == wanted }) {
            self.wanted = nil
            pick(made)
            if let row = rows.first(where: { $0.folder.path == made.path }) {
                _ = row.scrollToVisible(row.bounds)
                if list.focusedItem != nil { window?.makeFirstResponder(row) }
            }
        }
        refreshCrumbs()
        document.alphaValue = looker.isLooking ? 0.5 : 1
        spinner.isHidden = !looker.isLooking
        words.stringValue = looker.problem ?? (now == nil || looker.isLooking ? "" : folders.isEmpty ? "No folders in here." : "")
        words.isHidden = words.stringValue.isEmpty
        newButton.isEnabled = !looker.isLooking && looker.problem == nil && now != nil
        refreshUse()
        needsLayout = true
    }

    /// Without one picked, it is the folder that is open; not the whole home folder or disk by accident.
    private var chosen: RemoteFolders.Folder? {
        if let picked { return picked }
        guard looker.problem == nil, !looker.isLooking, let place, place != looker.home, place != "/" else { return nil }
        return .init(path: place, name: (place as NSString).lastPathComponent)
    }

    private func refreshUse() {
        rows.forEach { $0.isChosen = $0.folder.path == picked?.path }
        useButton.isEnabled = chosen != nil
        useButton.title = chosen.map { "Use \u{201C}\($0.name.count > 28 ? String($0.name.prefix(27)) + "\u{2026}" : $0.name)\u{201D}" } ?? "Use"
        needsLayout = true
    }

    func pick(_ folder: RemoteFolders.Folder) {
        guard picked?.path != folder.path else { return }
        picked = folder
        refreshUse()
    }

    func open(_ path: String?) {
        picked = nil
        looker.look(path)
    }

    /// The way there: "Home › code › app", the last ones where it is long.
    static func way(to path: String, home: String?) -> [(name: String, path: String)] {
        var parts: [(String, String)] = [], at = path
        while at != "/", at != home {
            parts.insert(((at as NSString).lastPathComponent, at), at: 0)
            at = (at as NSString).deletingLastPathComponent
        }
        return [(at == home ? "Home" : "Disk", at)] + parts
    }

    private func refreshCrumbs() {
        (crumbs as [NSView] + arrows).forEach { $0.removeFromSuperview() }
        let way = Self.way(to: place ?? "/", home: looker.home ?? place)
        // A folder outside the home folder is found from the disk's top.
        let start: [(name: String, path: String)] = looker.home != nil && way.first?.path == looker.home ? [("Disk", "/")] : []
        let shown = way.count > 4 ? [way[0]] + way.suffix(3) : way
        let all = start + shown
        crumbs = all.enumerated().map { index, part in
            let crumb = ProjectTextLinkButton(title: part.name.count > 22 ? String(part.name.prefix(21)) + "\u{2026}" : part.name, identifier: "aere.folders.crumb.\(index)",
                                              isQuiet: index < all.count - 1)
            crumb.onPress = { [weak self] in self?.open(part.path) }
            addSubview(crumb)
            return crumb
        }
        arrows = all.dropFirst().map { _ in
            let arrow = ScribbleLabels.body("\u{203A}", size: 12.5)
            arrow.setAccessibilityElement(false)
            addSubview(arrow)
            return arrow
        }
    }

    // MARK: Buttons

    @objc private func cancelPressed() { finish(nil) }
    @objc private func usePressed() { if let chosen { finish(chosen) } }

    private func finish(_ folder: RemoteFolders.Folder?) {
        let done = done
        self.done = nil
        done?(folder)
    }

    @objc private func newPressed() {
        guard let place, let link = RemoteMachines.shared.link(looker.machine) else { return }
        RemoteSettings.askName("New folder in \(looker.short(place))", note: "On \(link.name).", name: "untitled folder", button: "Create", in: window) { [weak self] name in
            guard let self else { return }
            guard !name.contains("/") else { return self.say("A folder\u{2019}s name can\u{2019}t have a / in it.") }
            let path = (place == "/" ? "" : place) + "/" + name
            link.press({ .project(id: $0, .makeFolder(path: path)) }, done: { [weak self] problem in
                guard let self, self.done != nil else { return }
                if let problem { return self.say(problem) }
                self.wanted = path
                self.looker.look(place)
            })
        }
    }

    /// Under the list, until the next thing that is done.
    private func say(_ problem: String) {
        words.stringValue = problem
        words.isHidden = false
        needsLayout = true
        NSAccessibility.post(element: words, notification: .valueChanged)
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let pad: CGFloat = 24, inner = bounds.width - 2 * pad
        icon.frame = NSRect(x: pad, y: 22, width: 46, height: 40)
        title.frame = NSRect(x: pad + 58, y: 20, width: inner - 58, height: 25)
        var x = pad + 54
        for (index, crumb) in crumbs.enumerated() {
            let width = min(crumb.preferredWidth, max(20, bounds.width - pad - x))
            crumb.frame = NSRect(x: x, y: 45, width: width, height: 20)
            x += width
            if arrows.indices.contains(index) {
                arrows[index].frame = NSRect(x: x, y: 46, width: 10, height: 17)
                x += 11
            }
        }
        let buttons = bounds.height - 20 - 30
        for (button, right) in [(useButton!, bounds.width - pad)] { button.frame = NSRect(x: right - ceil(button.intrinsicContentSize.width), y: buttons, width: ceil(button.intrinsicContentSize.width), height: 30) }
        let cancel = ceil(cancelButton.intrinsicContentSize.width)
        cancelButton.frame = NSRect(x: useButton.frame.minX - 10 - cancel, y: buttons, width: cancel, height: 30)
        newButton.frame = NSRect(x: pad, y: buttons, width: ceil(newButton.intrinsicContentSize.width), height: 30)
        spinner.frame = NSRect(x: bounds.width - pad - 18, y: 24, width: 18, height: 18)
        let hasWords = !words.isHidden, height = hasWords ? SettingsText.height(words, inner - 40) : 0
        let top: CGFloat = 78, bottom = buttons - 16
        if rows.isEmpty {
            words.frame = NSRect(x: pad + 20, y: floor((top + bottom - height) / 2), width: inner - 40, height: height)
        } else {
            words.frame = NSRect(x: pad + 20, y: bottom - height, width: inner - 40, height: height)
        }
        box = NSRect(x: pad, y: top, width: inner, height: bottom - top - (hasWords && !rows.isEmpty ? height + 8 : 0))
        let scrollFrame = box.insetBy(dx: 5, dy: 5)
        scroll.frame = scrollFrame.isNull || scrollFrame.isEmpty ? .zero : scrollFrame
        let width = scroll.contentSize.width
        for (index, row) in rows.enumerated() { row.frame = NSRect(x: 0, y: CGFloat(index) * RemoteFolderRow.height, width: width, height: RemoteFolderRow.height) }
        document.frame = NSRect(x: 0, y: 0, width: width, height: max(scroll.contentSize.height, CGFloat(rows.count) * RemoteFolderRow.height))
        needsDisplay = true
    }
    private var box = NSRect.zero

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setFillColor(AereTheme.Swatch.card.cgColor(dark: dark))
        ctx.fill(bounds)
        ScribbleFlat.stroke(ctx, CGPath(roundedRect: box, cornerWidth: 10, cornerHeight: 10, transform: nil), .inkFaint, width: 1.3, dark: dark)
    }
}
