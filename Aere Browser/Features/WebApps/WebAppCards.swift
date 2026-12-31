//
//  WebAppCards.swift
//  Aere Browser
//
//  (Apps 2026-12-10) The two web-app cards, drawn in Scribble:
//  - `aere.webAppCard` ("Add to Dock"): the icon (`aere.webAppCard.icon`, value = where it came from), Site Icon /
//    Initial / Choose… buttons, the name (`aere.webAppCard.name`, prefilled, editable), the start address
//    (`aere.webAppCard.address`, read only), Add / Cancel. Its value is "loading" until the site has been read, then
//    "ready"; a name typed meanwhile is kept.
//  - `aere.webAppsCard` ("Manage Web Apps"): the current profile's apps, each with its icon, an editable name
//    (`aere.webApps.name.<id>`, Return renames), Open, Icon…, Show in Finder and Remove (`aere.webApps.remove.<id>`,
//    asks at the button first).
//

import AppKit
import Foundation

/// A square icon picture with a Scribble frame; clicking it runs `onPress`.
final class WebAppIconView: ScribbleDrawnView {
    var image: NSImage? { didSet { needsDisplay = true } }
    var onPress: (() -> Void)?

    init(identifier: String, label: String) {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: label)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress?() }
    }
    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let face = bounds.insetBy(dx: 1, dy: 1)
        ScribbleCardPainter.drawCard(ctx, rect: NSRect(x: face.minX, y: face.minY, width: face.width - 4, height: face.height - 4),
                                     seed: AereTheme.seed(for: identifier?.rawValue ?? "webAppIcon"), dark: dark, radius: 10,
                                     offset: 3, face: .paper)
        guard let image else { return }
        let inner = NSRect(x: face.minX + 6, y: face.minY + 6, width: face.width - 16, height: face.height - 16)
        image.draw(in: inner, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
    }
}

/// "Add to Dock": what the app will be called and look like.
final class WebAppCard: OverlayCardView {
    let iconView = WebAppIconView(identifier: "aere.webAppCard.icon", label: "App icon")
    let nameBox = ScribbleFieldBox(identifier: "aere.webAppCard.name", placeholder: "App name")
    let addressLabel = ScribbleLabels.body("", size: 11.5)
    private let note = ScribbleLabels.body("It goes in Applications ▸ Aere Web Apps.",
                                           size: 11.5)
    private(set) var siteIconButton: ScribbleNSButton!
    private(set) var initialButton: ScribbleNSButton!
    private(set) var chooseButton: ScribbleNSButton!
    private(set) var addButton: ScribbleNSButton!
    private(set) var cancelButton: ScribbleNSButton!
    private(set) var draft: WebAppDraft
    private(set) var isReady = false
    /// The user typed a name: discovery no longer replaces it.
    private(set) var nameEdited = false
    /// The user picked an icon (Site Icon / Initial / Choose…): discovery no longer replaces it.
    private(set) var iconEdited = false
    /// Add was pressed: one app per card (a second Return or press does nothing), and while the site is still being
    /// read the app is made as soon as it has been.
    private(set) var addRequested = false
    var onAdd: ((WebAppDraft, String) -> Void)?
    var onChooseIcon: (() async -> Data?)?
    private var chooseGeneration = 0

    init(draft: WebAppDraft, ready: Bool) {
        self.draft = draft
        super.init(identifier: "aere.webAppCard", title: "Add to Dock")
        nameBox.field.delegate = self
        nameBox.field.stringValue = draft.name
        ScribbleLabels.identify(addressLabel, "aere.webAppCard.address")
        addressLabel.lineBreakMode = .byTruncatingMiddle
        ScribbleLabels.identify(note, "aere.webAppCard.note")
        note.lineBreakMode = .byWordWrapping
        note.maximumNumberOfLines = 3
        siteIconButton = .make("Site Icon", identifier: "aere.webAppCard.useSiteIcon", target: self, action: #selector(siteIconClicked))
        initialButton = .make("Initial", identifier: "aere.webAppCard.useInitial", target: self, action: #selector(initialClicked))
        chooseButton = .make("Choose…", identifier: "aere.webAppCard.chooseIcon", target: self, action: #selector(chooseClicked))
        addButton = .make("Add", identifier: "aere.webAppCard.add", style: .primary, target: self, action: #selector(addClicked))
        cancelButton = .make("Cancel", identifier: "aere.webAppCard.cancel", target: self, action: #selector(cancelClicked))
        iconView.onPress = { [weak self] in self?.chooseClicked() }
        onSubmit = { [weak self] in self?.addClicked() }
        [iconView, nameBox, addressLabel, note, siteIconButton, initialButton, chooseButton, addButton, cancelButton].forEach(addSubview)
        apply(draft, ready: ready)
        focus(nameBox.field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Shows what discovery found (a name the user typed stays).
    func apply(_ draft: WebAppDraft, ready: Bool) {
        let typed = nameBox.field.stringValue
        let chosen = (self.draft.iconPNG, self.draft.iconSource)
        self.draft = draft
        if nameEdited { self.draft.name = typed } else { nameBox.field.stringValue = draft.name }
        if iconEdited { (self.draft.iconPNG, self.draft.iconSource) = chosen }
        isReady = ready
        setAccessibilityValue(ready ? "ready" : "loading")
        addressLabel.stringValue = draft.startURL.absoluteString
        showIcon()
        siteIconButton.isEnabled = draft.siteIconPNG != nil
        needsLayout = true
        if ready, addRequested { submit() }
    }

    /// The app couldn't be made: Add works again.
    func addFailed() {
        addRequested = false
        addButton.isEnabled = true
    }

    private func showIcon(_ predecoded: NSImage? = nil) {
        if let predecoded {
            iconView.image = predecoded
        } else {
            iconView.image = draft.iconPNG.flatMap(NSImage.init(data:))
        }
        iconView.setAccessibilityValue(draft.iconSource.rawValue)
    }

    @objc func controlTextDidChange(_ obj: Notification) {
        nameEdited = true
    }

    @objc private func siteIconClicked() {
        guard let site = draft.siteIconPNG else { return }
        chooseGeneration += 1
        draft.iconPNG = site
        draft.iconSource = draft.siteIconSource ?? .page
        iconEdited = true
        showIcon()
    }

    @objc private func initialClicked() {
        chooseGeneration += 1
        let name = WebAppManifestParser.cleanName(nameBox.field.stringValue) ?? draft.name
        draft.iconPNG = WebAppCenter.initialPNG(for: name)
        draft.iconSource = .initial
        iconEdited = true
        showIcon()
    }

    @objc private func chooseClicked() {
        guard let onChooseIcon else { return }
        chooseGeneration += 1
        let token = chooseGeneration
        let task = Task { @MainActor [weak self] in
            guard let png = await onChooseIcon() else { return }
            let image = await Task.detached(priority: .userInitiated) {
                WebAppCenter.decodeDisplayImage(png)
            }.value
            guard let self, self.chooseGeneration == token else { return }
            self.draft.iconPNG = png
            self.draft.iconSource = .chosen
            self.iconEdited = true
            self.showIcon(image)
        }
        WebAppCenter.shared.trackIconWork(task)
    }

    @objc private func addClicked() {
        guard !addRequested else { return }
        addRequested = true
        addButton.isEnabled = false
        if isReady { submit() }
    }

    private func submit() {
        var final = draft
        let typed = nameBox.field.stringValue
        // An initial follows the name the app ends up with.
        if final.iconSource == .initial, let name = WebAppManifestParser.cleanName(typed) { final.iconPNG = WebAppCenter.initialPNG(for: name) }
        onAdd?(final, typed)
    }
    @objc private func cancelClicked() { onCancel?() }

    private let width: CGFloat = 420
    private let iconSide: CGFloat = 100

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let h: CGFloat = 16 + titleLabel.fittingSize.height + 14 + iconSide + 12 + 16 + 10 + 36 + Self.padding
            + AereTheme.shadowOffset + 2
        return NSSize(width: min(width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        iconView.frame = NSRect(x: r.minX, y: r.minY, width: iconSide, height: iconSide)
        let x = iconView.frame.maxX + 14
        nameBox.frame = NSRect(x: x, y: r.minY, width: r.maxX - x, height: 38)
        addressLabel.frame = NSRect(x: x + 2, y: nameBox.frame.maxY + 4, width: r.maxX - x - 2, height: 16)
        var bx = x
        for button in [siteIconButton!, initialButton!, chooseButton!] {
            let size = button.intrinsicContentSize
            button.frame = NSRect(x: bx, y: addressLabel.frame.maxY + 6, width: size.width, height: size.height)
            bx += size.width + 6
        }
        note.frame = NSRect(x: r.minX, y: max(iconView.frame.maxY, siteIconButton.frame.maxY) + 12, width: r.width, height: 16)
        let y = note.frame.maxY + 10
        let add = addButton.intrinsicContentSize, cancel = cancelButton.intrinsicContentSize
        addButton.frame = NSRect(x: r.maxX - add.width, y: y, width: add.width, height: add.height)
        cancelButton.frame = NSRect(x: addButton.frame.minX - 8 - cancel.width, y: y, width: cancel.width, height: cancel.height)
    }
}

/// "Manage Web Apps": the profile's apps.
final class WebAppsCard: OverlayCardView {
    struct Row {
        let id: UUID
        let view: KeyedItemView
        let iconView: WebAppIconView
        let nameBox: ScribbleFieldBox
        let buttons: [ScribbleNSButton]
        let reveal: ScribbleNSButton
    }

    private let emptyLabel = ScribbleLabels.body("No web apps yet. Right-click a tab to add one.",
                                                 size: 12)
    private let scrollView = NSScrollView()
    private let listView = FlippedView()
    private let keyed = KeyedItemList(markIdentifier: "aere.webApps.focusMark")
    private(set) var rows: [Row] = []
    private var actions: [String: () -> Void] = [:]
    private(set) var closeButton: ScribbleNSButton!

    var onOpen: ((UUID) -> Void)?
    var onRename: ((UUID, String) -> Bool)?
    var onChangeIcon: ((UUID) -> Void)?
    var onReveal: ((UUID) -> Void)?
    var onRemove: ((UUID) -> Void)?

    init() {
        super.init(identifier: "aere.webAppsCard", title: "Web Apps")
        ScribbleLabels.identify(emptyLabel, "aere.webApps.empty")
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.maximumNumberOfLines = 3
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = listView
        closeButton = .make("Done", identifier: "aere.webApps.done", style: .primary, target: self, action: #selector(doneClicked))
        [emptyLabel, scrollView, closeButton].forEach(addSubview)
        keyed.onEscape = { [weak self] in self?.onCancel?() }
    }

    private func menu(for id: UUID) -> ItemMenu {
        ItemMenu(
            open: [.init("Open", "aere.menu.openWebApp") { [weak self] in self?.onOpen?(id) }],
            own: [.action(.init("Change Icon…", "aere.menu.webAppIcon") { [weak self] in self?.onChangeIcon?(id) }),
                  .action(.init("Show in Finder", "aere.menu.revealWebApp", isEnabled: WebAppCenter.shared.app(id)?.launcherPath != nil) { [weak self] in
                      self?.onReveal?(id)
                  })],
            rename: .init("Rename…", "aere.menu.renameWebApp") { [weak self] in self?.rename(id) },
            delete: [.init("Remove…", "aere.menu.removeWebApp") { [weak self] in self?.removeClicked(id) }]
        )
    }

    private func rename(_ id: UUID) { rows.first { $0.id == id }.map { focus($0.nameBox.field) } }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static let rowHeight: CGFloat = 64

    /// Rebuilds the list (after a change).
    func reload(_ apps: [WebAppRecord], icon: (WebAppRecord) -> NSImage?) {
        keyed.update {
            makeRows(apps, icon: icon)
            return rows.map(\.view)
        }
        emptyLabel.isHidden = !apps.isEmpty
        scrollView.isHidden = apps.isEmpty
        needsLayout = true
        superview?.needsLayout = true
    }

    private func makeRows(_ apps: [WebAppRecord], icon: (WebAppRecord) -> NSImage?) {
        rows.forEach { $0.view.removeFromSuperview() }
        rows = []
        actions = [:]
        for app in apps {
            let id = app.id
            let iconView = WebAppIconView(identifier: "aere.webApps.iconImage.\(id.uuidString)", label: "Icon of \(app.name)")
            iconView.image = icon(app)
            iconView.onPress = { [weak self] in self?.onChangeIcon?(id) }
            let nameBox = ScribbleFieldBox(identifier: "aere.webApps.name.\(id.uuidString)", placeholder: "App name")
            nameBox.field.stringValue = app.name
            nameBox.field.delegate = self
            let open = button("Open", "aere.webApps.open.\(id.uuidString)") { [weak self] in self?.onOpen?(id) }
            let iconButton = button("Icon…", "aere.webApps.icon.\(id.uuidString)") { [weak self] in self?.onChangeIcon?(id) }
            let reveal = button("Show in Finder", "aere.webApps.reveal.\(id.uuidString)") { [weak self] in self?.onReveal?(id) }
            reveal.isEnabled = app.launcherPath != nil
            let remove = button("Remove…", "aere.webApps.remove.\(id.uuidString)") { [weak self] in self?.removeClicked(id) }
            let view = KeyedItemView(itemID: id.uuidString)
            view.onOpen = { [weak self] in self?.onOpen?(id) }
            view.onRename = { [weak self] in self?.rename(id) }
            view.onDelete = { [weak self] in self?.removeClicked(id) }
            view.itemMenu = { [weak self] in self?.menu(for: id) ?? ItemMenu() }
            let row = Row(id: id, view: view, iconView: iconView, nameBox: nameBox, buttons: [open, iconButton, reveal, remove], reveal: reveal)
            [iconView, nameBox].forEach(view.addSubview)
            row.buttons.forEach(view.addSubview)
            listView.addSubview(view)
            rows.append(row)
        }
    }

    func refreshRevealButtons() {
        for row in rows { row.reveal.isEnabled = WebAppCenter.shared.app(row.id)?.launcherPath != nil }
    }

    func setIcon(_ image: NSImage?, for id: UUID) {
        rows.first { $0.id == id }?.iconView.image = image
    }

    private func button(_ title: String, _ identifier: String, _ action: @escaping () -> Void) -> ScribbleNSButton {
        actions[identifier] = action
        return .make(title, identifier: identifier, target: self, action: #selector(rowButtonClicked(_:)))
    }

    @objc private func rowButtonClicked(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        actions[id]?()
    }

    private func removeClicked(_ id: UUID) {
        // (Its name now: a rename doesn't make the list again.)
        guard let name = WebAppCenter.shared.app(id)?.name else { return }
        ItemDeleteConfirm.ask("Remove “\(name)”? Its app goes from Applications ▸ Aere Web Apps. The site's own data stays in this profile.",
                              identifier: "aere.webAppRemoveAsk", deleteTitle: "Remove",
                              at: rows.first { $0.id == id }?.buttons.last ?? self) { [weak self] in
            self?.onRemove?(id)  // (nothing when it is gone already)
        }
    }

    @objc private func doneClicked() { onCancel?() }

    /// Return in a name field renames that app (an empty or unchanged name puts the old one back).
    override func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)), let row = rows.first(where: { $0.nameBox.field === control }) {
            commit(row)
            return true
        }
        return super.control(control, textView: textView, doCommandBy: commandSelector)
    }

    @objc func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, let row = rows.first(where: { $0.nameBox.field === field }) else { return }
        commit(row)
    }

    private func commit(_ row: Row) {
        let text = row.nameBox.field.stringValue
        if onRename?(row.id, text) != true {
            row.nameBox.field.stringValue = WebAppCenter.shared.app(row.id)?.name ?? text
        } else if let cleaned = WebAppCenter.shared.app(row.id)?.name {
            row.nameBox.field.stringValue = cleaned
        }
    }

    private let width: CGFloat = 600

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let listHeight = rows.isEmpty ? 20 : min(CGFloat(rows.count), 5) * Self.rowHeight
        let h = 16 + titleLabel.fittingSize.height + 14 + listHeight + 12 + 36 + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        let listHeight = rows.isEmpty ? 20 : min(CGFloat(rows.count), 5) * Self.rowHeight
        emptyLabel.frame = NSRect(x: r.minX, y: r.minY, width: r.width, height: 20)
        scrollView.frame = NSRect(x: r.minX, y: r.minY, width: r.width, height: listHeight)
        listView.frame = NSRect(x: 0, y: 0, width: r.width, height: CGFloat(rows.count) * Self.rowHeight)
        for (index, row) in rows.enumerated() {
            row.view.frame = NSRect(x: 0, y: CGFloat(index) * Self.rowHeight, width: r.width, height: Self.rowHeight)
            let y: CGFloat = 6
            row.iconView.frame = NSRect(x: 6, y: y, width: 52, height: 52)
            var bx = r.width - 8
            for button in row.buttons.reversed() {
                let size = button.intrinsicContentSize
                bx -= size.width
                button.frame = NSRect(x: bx, y: y + 10, width: size.width, height: size.height)
                bx -= 4
            }
            row.nameBox.frame = NSRect(x: 66, y: y + 8, width: max(80, bx - 70), height: 36)
        }
        let done = closeButton.intrinsicContentSize
        closeButton.frame = NSRect(x: r.maxX - done.width, y: r.minY + listHeight + 12, width: done.width, height: done.height)
    }
}
