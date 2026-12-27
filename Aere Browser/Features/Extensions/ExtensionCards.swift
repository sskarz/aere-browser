//
//  ExtensionCards.swift
//  Aere Browser
//
//  (M6, F4.4) Extension chrome, all AppKit so tests can find and press it:
//    • ExtensionsToolbarView — a row under the address pill with one button per enabled extension of the
//      window's profile (`aere.extensionAction.<record id>`); hidden when there are none.
//    • ExtensionsManagerCard — the in-window list (toggle, (M9) "Private" switch, remove), the Load button and
//      the error banner.
//    • ExtensionPermissionCard — "Allow <name>?" with the API permissions and sites it asks for; at install
//      (M9) also "Allow in Private Windows" (off by default).
//    • ExtensionPopupCard — hosts the action's `popupWebView`; dismissing the card closes the popup.
//

import AppKit
import Foundation
import WebKit

/// (M15b) What one toolbar button shows: the action's icon, label and badge for the window's selected tab.
struct ExtensionToolbarEntry: Equatable {
    var id: UUID
    var name: String
    var icon: NSImage?
    /// The action's badge text (`chrome.action.setBadgeText`), "" for none.
    var badge = ""
    /// The badge changed since the user last opened the extension (drawn in the accent).
    var badgeIsUnread = false
    var isEnabled = true
}

/// (M15b) A toolbar button that also draws its action's badge (bottom right, ink pill; accent while unread).
final class ExtensionToolbarButton: ScribbleIconButton {
    var badge = "" {
        didSet {
            guard badge != oldValue else { return }
            setAccessibilityValue(badge)
            needsDisplay = true
        }
    }
    var badgeIsUnread = false { didSet { if badgeIsUnread != oldValue { needsDisplay = true } } }
    /// (2026-12-09) Right click (or control-click): Manage / Disable / Remove, as Zen's toolbar icons.
    var menuProvider: (() -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() ?? super.menu(for: event) }

    override func rightMouseDown(with event: NSEvent) {
        guard let menu = menuProvider?() else { return super.rightMouseDown(with: event) }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    /// Chrome shows about four characters; longer text is cut.
    static let maxBadgeCharacters = 4

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let text = String(badge.prefix(Self.maxBadgeCharacters))
        guard !text.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: AereTheme.nsBodyFont(size: 8.5, weight: .bold),
            .foregroundColor: AereTheme.Swatch.paper.resolved(dark: dark),
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let size = string.size()
        let height: CGFloat = 11
        let width = min(bounds.width, max(height, ceil(size.width) + 5))
        let rect = CGRect(x: bounds.maxX - width, y: bounds.maxY - height, width: width, height: height)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: height / 2, cornerHeight: height / 2, transform: nil))
        ctx.setFillColor((badgeIsUnread ? AereTheme.Swatch.accent : AereTheme.Swatch.ink).cgColor(dark: dark))
        ctx.fillPath()
        string.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
    }
}

final class ExtensionsToolbarView: FlippedView {
    private(set) var buttons: [ExtensionToolbarButton] = []
    private var ids: [UUID] = []
    var onAction: ((UUID) -> Void)?
    /// (2026-12-09) The context menu of one extension's button.
    var menuProvider: ((UUID) -> NSMenu?)?

    static let rowHeight: CGFloat = 28

    /// (Tabs on top) One line with no more than so many; a button lists the others (nil: all of them, in rows).
    var most: Int? {
        didSet {
            guard most != oldValue else { return }
            needsLayout = true
            layoutSubtreeIfNeeded()
        }
    }
    private(set) lazy var restButton: ScribbleIconButton = {
        let button = ScribbleIconButton(glyph: .puzzle, identifier: "aere.extensionsRest", label: "More Extensions")
        button.target = self
        button.action = #selector(restClicked)
        button.isHidden = true
        addSubview(button)
        return button
    }()
    /// How many stand in the line. (One alone never gives its place to the button that would list it.)
    private var inLine: Int {
        guard let most, buttons.count > most else { return buttons.count }
        return buttons.count == 1 ? 1 : max(0, most)
    }
    var lineWidth: CGFloat {
        let count = inLine + (inLine < buttons.count ? 1 : 0)
        return max(0, CGFloat(count) * (Self.rowHeight + Self.spacing) - Self.spacing)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        ScribbleLabels.identify(self, "aere.extensionsToolbar", label: "Extensions")
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// (M15b QA) Buttons wrap onto more rows when they don't fit one (before, the ones past the sidebar's edge were
    /// out of reach, #347). `preferredHeight` uses the width from the last layout, else one row.
    var preferredHeight: CGFloat { height(forWidth: bounds.width > 0 ? bounds.width : .infinity) }

    static let spacing: CGFloat = 4

    /// A width that isn't finite (no layout yet) means one row; the count is clamped before the Int conversion
    /// (a huge width trapped converting to Int, #347).
    static func columns(forWidth width: CGFloat) -> Int {
        guard width.isFinite, width > 0 else { return width > 0 ? 10_000 : 1 }
        return max(1, Int(min((width + spacing) / (rowHeight + spacing), 10_000)))
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        guard !buttons.isEmpty else { return 0 }
        let columns = Self.columns(forWidth: width)
        let rows = (buttons.count + columns - 1) / columns
        return CGFloat(rows) * Self.rowHeight + CGFloat(rows - 1) * Self.spacing
    }

    /// Rebuilds the buttons only when the list changed; otherwise updates icons, badges and labels in place.
    func setExtensions(_ list: [ExtensionToolbarEntry]) {
        if list.map(\.id) != ids {
            buttons.forEach { $0.removeFromSuperview() }
            ids = list.map(\.id)
            buttons = list.enumerated().map { index, entry in
                let button = ExtensionToolbarButton(glyph: .puzzle, identifier: "aere.extensionAction.\(entry.id.uuidString)",
                                                    label: entry.name)
                button.tag = index
                button.target = self
                button.action = #selector(buttonClicked(_:))
                let id = entry.id
                button.menuProvider = { [weak self] in self?.menuProvider?(id) }
                addSubview(button)
                return button
            }
            isHidden = buttons.isEmpty
            needsLayout = true
        }
        for (button, entry) in zip(buttons, list) {
            // (M7) The extension's own icon (action icon, else manifest icon); the puzzle glyph only without one.
            // (M15b) The action's icon, title and badge can differ per tab.
            if let icon = entry.icon { button.iconImage = icon }
            button.badge = entry.badge
            button.badgeIsUnread = entry.badgeIsUnread
            if button.toolTip != entry.name {
                button.toolTip = entry.name
                button.setAccessibilityLabel(entry.name)
            }
            if button.isEnabled != entry.isEnabled { button.isEnabled = entry.isEnabled }
        }
    }

    /// The button of one extension, or of the list it is in (nil: it isn't in the toolbar).
    func button(for id: UUID) -> NSView? {
        ids.firstIndex(of: id).flatMap { buttons.indices.contains($0) ? buttons[$0].isHidden ? restButton : buttons[$0] : nil }
    }

    @objc private func restClicked() {
        let menu = NSMenu()
        for button in buttons where button.isHidden {
            let item = NSMenuItem(title: button.badge.isEmpty ? button.accessibilityLabel() ?? "" : "\(button.accessibilityLabel() ?? "") (\(button.badge))",
                                  action: #selector(restPicked(_:)), keyEquivalent: "")
            item.target = self
            item.tag = button.tag
            item.isEnabled = button.isEnabled
            item.image = button.iconImage.flatMap { icon in
                let small = icon.copy() as? NSImage
                small?.size = NSSize(width: 16, height: 16)
                return small
            }
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: restButton.bounds.maxY + 4), in: restButton)
    }

    @objc private func restPicked(_ item: NSMenuItem) {
        guard ids.indices.contains(item.tag) else { return }
        onAction?(ids[item.tag])
    }

    @objc private func buttonClicked(_ sender: NSButton) {
        guard ids.indices.contains(sender.tag) else { return }
        onAction?(ids[sender.tag])
    }

    override func layout() {
        super.layout()
        if most != nil {
            let step = Self.rowHeight + Self.spacing
            for (index, button) in buttons.enumerated() {
                button.isHidden = index >= inLine
                button.frame = NSRect(x: CGFloat(min(index, inLine)) * step, y: 0, width: Self.rowHeight, height: Self.rowHeight)
            }
            restButton.isHidden = inLine >= buttons.count
            restButton.frame = NSRect(x: CGFloat(inLine) * step, y: 0, width: Self.rowHeight, height: Self.rowHeight)
            return
        }
        if buttons.contains(where: \.isHidden) { restButton.isHidden = true }
        buttons.forEach { $0.isHidden = false }
        let columns = Self.columns(forWidth: bounds.width)
        for (index, button) in buttons.enumerated() {
            let column = index % columns, row = index / columns
            button.frame = NSRect(x: CGFloat(column) * (Self.rowHeight + Self.spacing),
                                  y: CGFloat(row) * (Self.rowHeight + Self.spacing), width: Self.rowHeight, height: Self.rowHeight)
        }
    }
}

/// One installed extension: toggle, name + version, (M9) "Private" switch, remove.
final class ExtensionRowView: KeyedItemView {
    let toggle: ScribbleToggle
    /// (2026-12-09) "Remove…" in words (was a bare ×); it asks first (`BrowserWindowController.confirmRemoveExtension`).
    let removeButton: ScribbleNSButton
    /// (M9) "Allow in Private Windows".
    let privateToggle: ScribbleToggle
    private let privateLabel = ScribbleLabels.body("Private", size: 11, weight: .medium)
    private let nameLabel: NSTextField
    private let detailLabel: NSTextField

    static let height: CGFloat = 40

    init(record: ExtensionRecord, isLoaded: Bool) {
        let id = record.id.uuidString
        toggle = ScribbleToggle(identifier: "aere.extensionToggle.\(id)", label: "Enabled", isOn: record.isEnabled)
        removeButton = ScribbleNSButton.make("Remove…", identifier: "aere.extensionRemove.\(id)", target: nil, action: nil)
        removeButton.setAccessibilityLabel("Remove \(record.name)")
        removeButton.toolTip = "Remove this extension and its data in this profile"

        privateToggle = ScribbleToggle(identifier: "aere.extensionPrivateToggle.\(id)", label: "Allow in Private Windows",
                                       isOn: record.allowsPrivate)
        nameLabel = ScribbleLabels.body(record.name, size: 13, swatch: record.isEnabled ? .ink : .inkSecondary, weight: .medium)
        var detail = record.version.isEmpty ? "" : "Version \(record.version)"
        if record.isEnabled, !isLoaded { detail += detail.isEmpty ? "Loading…" : " · Loading…" }
        if !record.deniedPermissions.isEmpty || !record.deniedMatchPatterns.isEmpty {
            detail += detail.isEmpty ? "Permissions denied" : " · Permissions denied"
        }
        detailLabel = ScribbleLabels.body(detail, size: 11)
        super.init(itemID: id)
        nameLabel.lineBreakMode = .byTruncatingTail
        [toggle, nameLabel, detailLabel, privateToggle, privateLabel, removeButton].forEach(addSubview)
        ScribbleLabels.identify(self, "aere.extensionRow.\(id)", label: record.name)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityValue(record.isEnabled ? "on" : "off")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        toggle.frame = NSRect(x: 4, y: 8, width: 24, height: 24)
        let removeWidth = max(78, removeButton.intrinsicContentSize.width + 6)
        removeButton.frame = NSRect(x: bounds.width - 4 - removeWidth, y: 4, width: removeWidth, height: 32)
        let labelWidth = privateLabel.fittingSize.width
        privateLabel.frame = NSRect(x: removeButton.frame.minX - 8 - labelWidth, y: (bounds.height - privateLabel.fittingSize.height) / 2,
                                    width: labelWidth, height: privateLabel.fittingSize.height)
        privateToggle.frame = NSRect(x: privateLabel.frame.minX - 26, y: 8, width: 24, height: 24)
        let x: CGFloat = 32
        let width = privateToggle.frame.minX - 8 - x
        nameLabel.frame = NSRect(x: x, y: 3, width: width, height: nameLabel.fittingSize.height)
        detailLabel.frame = NSRect(x: x, y: nameLabel.frame.maxY, width: width, height: detailLabel.fittingSize.height)
    }
}

/// One curated recommended extension row in `ExtensionsManagerCard`.
final class RecommendedExtensionRowView: FlippedView {
    let installButton: ScribbleNSButton
    private let nameLabel: NSTextField
    private let subtitleLabel: NSTextField
    var onInstall: (() -> Void)?

    static let height: CGFloat = 38

    init(extensionItem: RecommendedExtension, isInstalled: Bool) {
        installButton = .make(
            isInstalled ? "Installed" : "Install",
            identifier: "aere.extensionRecommendedInstall.\(extensionItem.id)",
            style: .secondary,
            target: nil,
            action: nil
        )
        installButton.isEnabled = !isInstalled
        installButton.labelSwatch = isInstalled ? .inkSecondary : .ink
        installButton.setAccessibilityValue(isInstalled ? "installed" : "available")
        nameLabel = ScribbleLabels.body(extensionItem.name, size: 12.5, swatch: .ink, weight: .medium)
        subtitleLabel = ScribbleLabels.body(extensionItem.subtitle, size: 11, swatch: .inkSecondary)
        super.init(frame: .zero)
        installButton.target = self
        installButton.action = #selector(installClicked)
        nameLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.lineBreakMode = .byTruncatingTail
        [nameLabel, subtitleLabel, installButton].forEach(addSubview)
        ScribbleLabels.identify(self, "aere.extensionRecommendedRow.\(extensionItem.id)", label: extensionItem.name)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func installClicked() { onInstall?() }

    override func layout() {
        super.layout()
        let btnSize = installButton.intrinsicContentSize
        installButton.frame = NSRect(x: bounds.width - btnSize.width,
                                     y: (bounds.height - btnSize.height) / 2,
                                     width: btnSize.width,
                                     height: btnSize.height)
        let textWidth = max(0, installButton.frame.minX - 8)
        nameLabel.frame = NSRect(x: 0, y: 3, width: textWidth, height: nameLabel.fittingSize.height)
        subtitleLabel.frame = NSRect(x: 0, y: nameLabel.frame.maxY, width: textWidth, height: subtitleLabel.fittingSize.height)
    }
}

final class ExtensionsManagerCard: OverlayCardView {
    private let manager: ExtensionManager
    private let profileID: UUID
    private(set) var loadButton: ScribbleNSButton!
    private(set) var checkUpdatesButton: ScribbleNSButton!
    /// (M15b) A Chrome Web Store or Firefox Add-ons address (or bare CWS extension id) and its install button.
    let storeBox = ScribbleFieldBox(identifier: "aere.extensionStoreURLInput",
                                    placeholder: "Chrome Web Store or Firefox Add-ons URL / ID")
    private(set) var storeButton: ScribbleNSButton!
    var onStoreInstall: ((String) -> Void)?
    let errorBanner = ScribbleBanner(identifier: "aere.extensionErrorBanner")
    private let updateStatusLabel = ScribbleLabels.body("", size: 11, swatch: .inkSecondary)
    private let caption = ScribbleLabels.body("Installed in this profile", size: 11, weight: .semibold)
    private let emptyLabel = ScribbleLabels.body("No extensions yet.", size: 12)
    private let installedScrollView = NSScrollView()
    private let list = FlippedView()
    private(set) var rows: [ExtensionRowView] = []
    private let keyed = KeyedItemList(markIdentifier: "aere.extensions.focusMark")
    private let recommendedSection = FlippedView()
    private let recommendedCaption = ScribbleLabels.body("Recommended Extensions", size: 11, weight: .semibold)
    private let recommendedScrollView = NSScrollView()
    private let recommendedList = FlippedView()
    private(set) var recommendedRows: [RecommendedExtensionRowView] = []
    private var records: [ExtensionRecord] = []
    private var observer: NSObjectProtocol?
    var onLoad: (() -> Void)?
    /// Remove… on a row: the window asks at the row, then removes it.
    var onRemove: ((UUID) -> Void)?

    init(manager: ExtensionManager, profileID: UUID) {
        self.manager = manager
        self.profileID = profileID
        super.init(identifier: "aere.extensionsManager", title: "Extensions")
        loadButton = .make("Load Extension…", identifier: "aere.extensionLoadButton", style: .primary, target: self,
                           action: #selector(loadClicked))
        checkUpdatesButton = .make("Check for Updates", identifier: "aere.extensionCheckUpdatesButton", style: .secondary,
                                   target: self, action: #selector(checkUpdatesClicked))
        storeButton = .make("Add from Store", identifier: "aere.extensionStoreInstallButton", target: self,
                            action: #selector(storeClicked))
        ScribbleLabels.identify(updateStatusLabel, "aere.extensionUpdateStatus", label: "Update status")
        updateStatusLabel.setAccessibilityElement(true)
        updateStatusLabel.setAccessibilityRole(.staticText)
        updateStatusLabel.lineBreakMode = .byTruncatingTail

        installedScrollView.documentView = list
        installedScrollView.drawsBackground = false
        installedScrollView.hasVerticalScroller = true
        installedScrollView.autohidesScrollers = true
        installedScrollView.borderType = .noBorder

        ScribbleLabels.identify(recommendedSection, "aere.extensionRecommendedSection", label: "Recommended Extensions")
        recommendedSection.setAccessibilityElement(true)
        recommendedSection.setAccessibilityRole(.group)
        recommendedScrollView.documentView = recommendedList
        recommendedScrollView.drawsBackground = false
        recommendedScrollView.hasVerticalScroller = true
        recommendedScrollView.autohidesScrollers = true
        recommendedScrollView.borderType = .noBorder
        recommendedSection.addSubview(recommendedCaption)
        recommendedSection.addSubview(recommendedScrollView)

        onSubmit = { [weak self] in self?.storeClicked() }
        keyed.onEscape = { [weak self] in self?.onCancel?() }
        [loadButton, checkUpdatesButton, storeBox, storeButton, updateStatusLabel, errorBanner,
         caption, emptyLabel, installedScrollView, recommendedSection].forEach(addSubview)
        observer = NotificationCenter.default.addObserver(forName: ExtensionManager.didChangeNotification, object: manager,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        reload()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func overlayDidDismiss() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    @objc private func loadClicked() { onLoad?() }

    @objc private func checkUpdatesClicked() {
        manager.checkForUpdates(profileID: profileID)
    }

    @objc private func storeClicked() {
        let text = storeBox.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        onStoreInstall?(text)
    }

    func reload() {
        records = manager.workspace?.extensions.records(for: profileID) ?? []
        keyed.update {
            rows.forEach { $0.removeFromSuperview() }
            rows = records.map { record in
                let row = ExtensionRowView(record: record, isLoaded: manager.isLoaded(record.id))
                connect(row, record.id)
                list.addSubview(row)
                return row
            }
            return rows
        }
        emptyLabel.isHidden = !rows.isEmpty
        installedScrollView.isHidden = rows.isEmpty

        let updateText = manager.updater.isCheckingForUpdates
            ? "Checking for updates…"
            : (manager.updater.lastUpdateCheckSummary ?? "")
        updateStatusLabel.stringValue = updateText
        updateStatusLabel.setAccessibilityValue(updateText)
        updateStatusLabel.isHidden = updateText.isEmpty
        checkUpdatesButton.isEnabled = !manager.updater.isCheckingForUpdates

        let installedCRXIDs = Set(records.compactMap(\.crxID))
        recommendedRows.forEach { $0.removeFromSuperview() }
        recommendedRows = RecommendedExtension.curated.map { ext in
            let row = RecommendedExtensionRowView(extensionItem: ext, isInstalled: installedCRXIDs.contains(ext.id))
            row.onInstall = { [weak self] in
                self?.onStoreInstall?(ext.storeURL)
            }
            recommendedList.addSubview(row)
            return row
        }

        errorBanner.message = manager.lastError
        needsLayout = true
        superview?.needsLayout = true
    }

    /// By id throughout: the list may have changed while a menu was open.
    private func connect(_ row: ExtensionRowView, _ id: UUID) {
        for (button, action) in [(row.toggle, #selector(toggled(_:))), (row.privateToggle, #selector(privateToggled(_:))),
                                 (row.removeButton, #selector(removeClicked(_:)))] as [(NSButton, Selector)] {
            button.target = self
            button.action = action
        }
        row.onSpace = { [weak self] in self?.setEnabled(id) { !$0 } }
        row.onDelete = { [weak self] in self?.onRemove?(id) }
        row.itemMenu = { [weak self] in
            guard let self, let record = self.records.first(where: { $0.id == id }) else { return ItemMenu() }
            return ItemMenu(
                own: [.action(.init("Enabled", "aere.menu.extension.enabled", isOn: record.isEnabled) { self.setEnabled(id) { !$0 } }),
                      .action(.init("Allow in Private Windows", "aere.menu.extension.private", isOn: record.allowsPrivate) {
                          self.manager.workspace?.extensions.setAllowsPrivate(id, !record.allowsPrivate)
                      })],
                delete: [.init("Remove…", "aere.menu.extension.remove") { self.onRemove?(id) }])
        }
    }

    private func id(of sender: NSView) -> UUID? { (sender.superview as? ExtensionRowView).flatMap { UUID(uuidString: $0.itemID) } }

    private func setEnabled(_ id: UUID, _ change: (Bool) -> Bool) {
        guard let record = records.first(where: { $0.id == id }) else { return }
        manager.workspace?.extensions.setEnabled(id, change(record.isEnabled))
    }

    @objc private func toggled(_ sender: ScribbleToggle) { id(of: sender).map { setEnabled($0) { _ in sender.isOn } } }

    @objc private func privateToggled(_ sender: ScribbleToggle) {
        id(of: sender).map { manager.workspace?.extensions.setAllowsPrivate($0, sender.isOn) }
    }

    @objc private func removeClicked(_ sender: NSButton) { id(of: sender).map { onRemove?($0) } }

    /// The Remove… button of an installed extension's row ("Remove …?" is asked at it).
    func removeButton(for id: UUID) -> NSView? {
        records.firstIndex { $0.id == id }.flatMap { rows.indices.contains($0) ? rows[$0].removeButton : nil }
    }

    // MARK: Layout

    private let width: CGFloat = 480
    private let storeRowHeight: CGFloat = 36
    private let maxInstalledHeight: CGFloat = 140
    private let maxRecommendedHeight: CGFloat = 190
    private var bannerHeight: CGFloat { errorBanner.height(forWidth: width - 2 * Self.padding) }
    private var updateStatusHeight: CGFloat { updateStatusLabel.isHidden ? 0 : updateStatusLabel.fittingSize.height }
    private var installedContentHeight: CGFloat { CGFloat(rows.count) * ExtensionRowView.height }
    private var installedVisibleHeight: CGFloat {
        rows.isEmpty ? 24 : min(installedContentHeight, maxInstalledHeight)
    }
    private var recommendedContentHeight: CGFloat { CGFloat(recommendedRows.count) * RecommendedExtensionRowView.height }
    private var recommendedVisibleHeight: CGFloat { min(recommendedContentHeight, maxRecommendedHeight) }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        var h = 16 + titleLabel.fittingSize.height + 14
        h += max(loadButton.intrinsicContentSize.height, checkUpdatesButton.intrinsicContentSize.height) + 8
        h += storeRowHeight + 8
        let statusH = updateStatusHeight
        if statusH > 0 { h += statusH + 6 }
        let banner = bannerHeight
        if banner > 0 { h += banner + 6 }
        h += 20 + installedVisibleHeight + 10
        h += 20 + recommendedVisibleHeight
        h += Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let rect = contentRect
        let load = loadButton.intrinsicContentSize
        let check = checkUpdatesButton.intrinsicContentSize
        let topRowHeight = max(load.height, check.height)
        loadButton.frame = NSRect(x: rect.minX, y: rect.minY + (topRowHeight - load.height) / 2,
                                  width: load.width, height: load.height)
        checkUpdatesButton.frame = NSRect(x: rect.maxX - check.width, y: rect.minY + (topRowHeight - check.height) / 2,
                                          width: check.width, height: check.height)
        var y = rect.minY + topRowHeight + 8
        let store = storeButton.intrinsicContentSize
        storeButton.frame = NSRect(x: rect.maxX - store.width, y: y + (storeRowHeight - store.height) / 2, width: store.width,
                                   height: store.height)
        storeBox.frame = NSRect(x: rect.minX, y: y, width: storeButton.frame.minX - 8 - rect.minX, height: storeRowHeight)
        y += storeRowHeight + 8
        let statusH = updateStatusHeight
        updateStatusLabel.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: statusH)
        if statusH > 0 { y += statusH + 6 }
        let banner = bannerHeight
        errorBanner.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: banner)
        if banner > 0 { y += banner + 6 }
        caption.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: caption.fittingSize.height)
        y += 20
        emptyLabel.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: emptyLabel.fittingSize.height)
        let visibleInstalled = installedVisibleHeight
        installedScrollView.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: visibleInstalled)
        let installedRowWidth = installedScrollView.contentSize.width > 0 ? installedScrollView.contentSize.width : rect.width
        list.frame = NSRect(x: 0, y: 0, width: installedRowWidth, height: max(installedContentHeight, visibleInstalled))
        for (index, row) in rows.enumerated() {
            row.frame = NSRect(x: 0, y: CGFloat(index) * ExtensionRowView.height, width: installedRowWidth,
                               height: ExtensionRowView.height)
        }
        y += visibleInstalled + 10

        let visibleRecommended = recommendedVisibleHeight
        recommendedSection.frame = NSRect(x: rect.minX, y: y, width: rect.width, height: 20 + visibleRecommended)
        recommendedCaption.frame = NSRect(x: 0, y: 0, width: rect.width, height: recommendedCaption.fittingSize.height)
        recommendedScrollView.frame = NSRect(x: 0, y: 20, width: rect.width, height: visibleRecommended)
        let recRowWidth = recommendedScrollView.contentSize.width > 0 ? recommendedScrollView.contentSize.width : rect.width
        recommendedList.frame = NSRect(x: 0, y: 0, width: recRowWidth, height: max(recommendedContentHeight, visibleRecommended))
        for (index, row) in recommendedRows.enumerated() {
            row.frame = NSRect(x: 0, y: CGFloat(index) * RecommendedExtensionRowView.height, width: recRowWidth,
                               height: RecommendedExtensionRowView.height)
        }
    }
}

final class ExtensionPermissionCard: OverlayCardView {
    private let summary: NSTextField
    /// (M9) "Allow in Private Windows" (installs only; off by default).
    private(set) var privateToggle: ScribbleToggle?
    private let privateLabel = ScribbleLabels.body("Allow in Private Windows", size: 12, swatch: .ink, weight: .medium)
    var allowsPrivate: Bool { privateToggle?.isOn ?? false }
    private(set) var allowButton: ScribbleNSButton!
    private(set) var denyButton: ScribbleNSButton!
    /// true = Allow, false = Deny, nil = dismissed without an answer. Called once.
    var onAnswer: ((Bool?) -> Void)?
    /// (#932) Presses before this moment are ignored (cards an extension can make appear at a time it chooses).
    private var ignoresPressesUntil: Date?

    /// Ignores Allow / Deny presses for `seconds` from now and drops Return as the Allow key.
    func guardsPresses(for seconds: TimeInterval) {
        ignoresPressesUntil = Date().addingTimeInterval(seconds)
        allowButton.keyEquivalent = ""
        denyButton.keyEquivalent = ""
    }

    private var acceptsPresses: Bool { ignoresPressesUntil.map { Date() >= $0 } ?? true }

    init(name: String, permissions: [String], patterns: [String], offersPrivate: Bool = false) {
        var lines: [String] = []
        if !permissions.isEmpty { lines.append("It asks for: \(permissions.joined(separator: ", ")).") }
        if !patterns.isEmpty { lines.append("It wants to read and change: \(patterns.joined(separator: ", ")).") }
        summary = ScribbleLabels.body(lines.joined(separator: "\n"), size: 12, swatch: .ink)
        super.init(identifier: "aere.extensionPermissionCard", title: "Allow “\(name)”?")
        summary.maximumNumberOfLines = 0
        summary.lineBreakMode = .byWordWrapping
        allowButton = .make("Allow", identifier: "aere.extensionPermissionAllow", style: .primary, target: self,
                            action: #selector(allowClicked))
        denyButton = .make("Deny", identifier: "aere.extensionPermissionDeny", target: self, action: #selector(denyClicked))
        [summary, allowButton, denyButton].forEach(addSubview)
        if offersPrivate {
            let toggle = ScribbleToggle(identifier: "aere.extensionPermissionAllowPrivate", label: "Allow in Private Windows")
            privateToggle = toggle
            addSubview(toggle)
            addSubview(privateLabel)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func answer(_ value: Bool?) {
        let callback = onAnswer
        onAnswer = nil
        callback?(value)
    }

    @objc private func allowClicked() {
        guard acceptsPresses else { return }
        answer(true)
        onCancel?()
    }

    @objc private func denyClicked() {
        guard acceptsPresses else { return }
        answer(false)
        onCancel?()
    }

    override func overlayDidDismiss() { answer(nil) }

    private let width: CGFloat = 400

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let inner = min(width, maxWidth) - 2 * Self.padding
        summary.preferredMaxLayoutWidth = inner
        var h = 16 + titleLabel.fittingSize.height + 14
        h += summary.fittingSize.height + 14 + allowButton.intrinsicContentSize.height
        if privateToggle != nil { h += 24 + 12 }
        h += Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let rect = contentRect
        summary.preferredMaxLayoutWidth = rect.width
        summary.frame = NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: summary.fittingSize.height)
        var y = summary.frame.maxY + 14
        if let privateToggle {
            privateToggle.frame = NSRect(x: rect.minX - 3, y: y, width: 24, height: 24)
            let height = privateLabel.fittingSize.height
            privateLabel.frame = NSRect(x: rect.minX + 28, y: y + (24 - height) / 2, width: rect.width - 28, height: height)
            y += 24 + 12
        }
        let allow = allowButton.intrinsicContentSize
        allowButton.frame = NSRect(x: rect.maxX - allow.width, y: y, width: allow.width, height: allow.height)
        let deny = denyButton.intrinsicContentSize
        denyButton.frame = NSRect(x: allowButton.frame.minX - 8 - deny.width, y: y, width: deny.width, height: deny.height)
    }
}

final class ExtensionPopupCard: OverlayCardView {
    let action: WKWebExtension.Action
    let recordID: UUID
    private let host = FlippedView()

    init(action: WKWebExtension.Action, recordID: UUID, name: String) {
        self.action = action
        self.recordID = recordID
        super.init(identifier: "aere.extensionPopup", title: name)
        host.wantsLayer = true
        host.layer?.masksToBounds = true
        addSubview(host)
        if let webView = action.popupWebView {
            webView.removeFromSuperview()
            host.addSubview(webView)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var popupWebView: WKWebView? { action.popupWebView }

    /// (M15b) Set while a site access card stands in for the popup: the popup page keeps running (its script is
    /// waiting for the answer) and the card comes back afterwards.
    var keepsPopupOnDismiss = false

    override func overlayDidDismiss() {
        sizeTimer?.invalidate()
        sizeTimer = nil
        if !keepsPopupOnDismiss { action.closePopup() }
    }

    /// (M7) WebKit lays the popup page out at its own content size (`intrinsicContentSize`, min-content width) and
    /// ignores a larger frame, so the card sizes itself from that, within these bounds (Chrome caps popups at
    /// 800×600). Before the page reports a size, the old fixed size is used.
    static let minPopupSize = NSSize(width: 120, height: 40)
    static let maxPopupSize = NSSize(width: 800, height: 600)
    static let fallbackPopupSize = NSSize(width: 360, height: 260)
    private var sizeTimer: Timer?
    private var lastContentSize = NSSize.zero

    /// The popup page's own size, clamped.
    var popupSize: NSSize {
        guard let size = popupWebView?.intrinsicContentSize, size.width > 0, size.height > 0 else {
            return Self.fallbackPopupSize
        }
        return NSSize(width: min(max(size.width, Self.minPopupSize.width), Self.maxPopupSize.width),
                      height: min(max(size.height, Self.minPopupSize.height), Self.maxPopupSize.height))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        sizeTimer?.invalidate()
        sizeTimer = nil
        guard window != nil else { return }
        // WKWebView has no observable "content size changed" signal outside Auto Layout: poll it while the popup
        // is open (it's open for seconds, and only one at a time).
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkContentSize() }
        }
        RunLoop.main.add(timer, forMode: .common)
        sizeTimer = timer
        checkContentSize()
    }

    private func checkContentSize() {
        let size = popupSize
        guard size != lastContentSize else { return }
        lastContentSize = size
        needsLayout = true
        superview?.needsLayout = true
    }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let size = popupSize
        let width = max(size.width, titleLabel.fittingSize.width) + 2 * Self.padding + AereTheme.shadowOffset + 2
        let h = 16 + titleLabel.fittingSize.height + 14 + size.height + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let rect = contentRect
        let size = popupSize
        host.frame = NSRect(x: rect.minX, y: rect.minY, width: min(size.width, rect.width), height: min(size.height, rect.height))
        popupWebView?.frame = host.bounds
    }
}

/// (M15b) "Allow <extension> on <site>?" — an extension asked to read and change specific pages at run time.
/// Allow Once / Always Allow on This Site / Don't Allow; dismissing denies without remembering.
final class ExtensionSiteAccessCard: OverlayCardView {
    private let summary: NSTextField
    /// The sites line, as shown (tests).
    var summaryText: String { summary.stringValue }
    private(set) var onceButton: ScribbleNSButton!
    private(set) var alwaysButton: ScribbleNSButton!
    private(set) var denyButton: ScribbleNSButton!
    /// Called once: the answer, or nil when the card went away unanswered.
    var onAnswer: ((ExtensionManager.SiteAccessAnswer?) -> Void)?

    /// (M15b QA) Like the other questions a page or extension can trigger (#155, #186): button presses in the first
    /// `answerDelay` seconds are ignored, so a card that appears under the pointer can't take a click meant for
    /// what was there before (#344). Esc and a click outside (both refuse) always work.
    static var answerDelay: TimeInterval = 0.5
    private var shownAt: TimeInterval?
    /// Presses ignored because they came too soon (tests).
    private(set) var ignoredEarlyPresses = 0

    init(name: String, sites: [String], isPrivate: Bool = false) {
        let list = sites.prefix(4).joined(separator: ", ") + (sites.count > 4 ? " and \(sites.count - 4) more" : "")
        let memory = isPrivate ? "Answers here last until your private windows close."
            : ""
        summary = ScribbleLabels.body("It wants to read and change \(list)." + (memory.isEmpty ? "" : " " + memory), size: 12, swatch: .ink)
        let title = sites.count == 1 ? "Allow “\(name)” on \(sites[0])?" : "Allow “\(name)” on these sites?"
        super.init(identifier: "aere.extensionSiteAccessCard", title: title)
        summary.maximumNumberOfLines = 0
        summary.lineBreakMode = .byWordWrapping
        alwaysButton = .make("Always Allow on This Site", identifier: "aere.extensionSiteAccessAlways", style: .primary,
                             target: self, action: #selector(alwaysClicked))
        onceButton = .make("Allow Once", identifier: "aere.extensionSiteAccessOnce", target: self,
                           action: #selector(onceClicked))
        denyButton = .make("Don’t Allow", identifier: "aere.extensionSiteAccessDeny", target: self,
                           action: #selector(denyClicked))
        [summary, alwaysButton, onceButton, denyButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func answer(_ value: ExtensionManager.SiteAccessAnswer?) {
        let callback = onAnswer
        onAnswer = nil
        callback?(value)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, shownAt == nil { shownAt = ProcessInfo.processInfo.systemUptime }
    }

    /// Whether a press counts by now.
    var takesAnswers: Bool { shownAt.map { ProcessInfo.processInfo.systemUptime - $0 >= Self.answerDelay } ?? false }

    private var acceptsPress: Bool {
        let isTaken = takesAnswers
        if !isTaken { ignoredEarlyPresses += 1 }
        return isTaken
    }

    @objc private func alwaysClicked() { guard acceptsPress else { return }; answer(.allowAlways); onCancel?() }
    @objc private func onceClicked() { guard acceptsPress else { return }; answer(.allowOnce); onCancel?() }
    @objc private func denyClicked() { guard acceptsPress else { return }; answer(.deny); onCancel?() }

    override func overlayDidDismiss() { answer(nil) }

    private let width: CGFloat = 440

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let inner = min(width, maxWidth) - 2 * Self.padding
        summary.preferredMaxLayoutWidth = inner
        var h = 16 + titleLabel.fittingSize.height + 14
        h += summary.fittingSize.height + 14 + alwaysButton.intrinsicContentSize.height
        h += Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let rect = contentRect
        summary.preferredMaxLayoutWidth = rect.width
        summary.frame = NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: summary.fittingSize.height)
        let y = summary.frame.maxY + 14
        var x = rect.maxX
        for button in [alwaysButton!, onceButton!, denyButton!] {
            let size = button.intrinsicContentSize
            x -= size.width
            button.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
            x -= 8
        }
    }
}
