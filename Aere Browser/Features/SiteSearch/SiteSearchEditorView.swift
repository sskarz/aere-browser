//
//  SiteSearchEditorView.swift
//  Aere Browser
//
//  (M13b) Settings ▸ Search, "Search keywords" (`aere.siteSearchEditor`): the Command Bar's site-search keywords. Each row
//  (`aere.siteSearchEditor.row.<keyword>`) shows the keyword in a chip, the site's name and its URL, with Edit and
//  Delete (`aere.siteSearchEditor.edit.<keyword>` / `.delete.<keyword>`). The form below adds a site or, after
//  Edit, saves changes to it: Keyword / Name / URL with %s fields (`aere.siteSearchEditor.keywordField`,
//  `.nameField`, `.urlField`), Add or Save (`aere.siteSearchEditor.save`), Cancel while editing
//  (`aere.siteSearchEditor.cancel`); what's wrong shows in `aere.siteSearchEditor.message`. Restore Defaults
//  (`aere.siteSearchEditor.restoreDefaults`) puts the shipped list back. (Managing things) Delete and Restore Defaults can be
//  undone, and a row has the right-click menu and the keys (`KeyedItemView`).
//

import AppKit
import Foundation
import SwiftUI

/// One site: keyword chip, name, URL, Edit, Delete.
final class SiteSearchRowView: KeyedItemView {
    let engine: SiteSearchEngine
    let editButton: ScribbleNSButton
    let deleteButton: ScribbleNSButton
    private let keywordLabel: NSTextField
    private let nameLabel: NSTextField
    private let urlLabel: NSTextField

    static let height: CGFloat = 44
    /// Room for the focus line round the row.
    static let inset: CGFloat = 6

    init(engine: SiteSearchEngine, target: AnyObject, edit: Selector, delete: Selector) {
        self.engine = engine
        editButton = ScribbleNSButton.make("Edit", identifier: "aere.siteSearchEditor.edit.\(engine.keyword)", target: target,
                                           action: edit)
        editButton.setAccessibilityLabel("Edit \(engine.name)")
        deleteButton = ScribbleNSButton.make("Delete", identifier: "aere.siteSearchEditor.delete.\(engine.keyword)",
                                             target: target, action: delete)
        deleteButton.setAccessibilityLabel("Delete \(engine.name)")
        editButton.look = .flat
        deleteButton.look = .flat
        keywordLabel = ScribbleLabels.body(engine.keyword, size: 12, swatch: .ink, weight: .bold)
        nameLabel = ScribbleLabels.body(engine.name, size: 13, swatch: .ink, weight: .medium)
        urlLabel = ScribbleLabels.body(engine.template, size: 12, swatch: .settingsInkSecondary)
        urlLabel.lineBreakMode = .byTruncatingMiddle
        super.init(itemID: engine.id.uuidString)
        deleteButton.removesAtOnce = true
        ScribbleLabels.identify(self, "aere.siteSearchEditor.row.\(engine.keyword)",
                                label: "\(engine.keyword): \(engine.name)")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityValue(engine.template)
        [keywordLabel, nameLabel, urlLabel, editButton, deleteButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var chipRect: NSRect {
        let width = min(96, ceil(keywordLabel.fittingSize.width) + 20)
        return NSRect(x: Self.inset, y: (bounds.height - 24) / 2, width: width, height: 24)
    }

    override func layout() {
        super.layout()
        let chip = chipRect
        let keywordHeight = keywordLabel.fittingSize.height
        keywordLabel.frame = NSRect(x: chip.minX + 10, y: chip.midY - keywordHeight / 2, width: chip.width - 18,
                                    height: keywordHeight)
        let deleteWidth = deleteButton.intrinsicContentSize.width
        let height = ScribbleNSButton.flatHeight
        deleteButton.frame = NSRect(x: bounds.width - Self.inset - deleteWidth, y: (bounds.height - height) / 2, width: deleteWidth, height: height)
        let editWidth = editButton.intrinsicContentSize.width
        editButton.frame = NSRect(x: deleteButton.frame.minX - 8 - editWidth, y: deleteButton.frame.minY, width: editWidth, height: height)
        let textX = max(chip.maxX + 12, 84 + Self.inset)
        let textWidth = max(0, editButton.frame.minX - 10 - textX)
        let nameHeight = nameLabel.fittingSize.height
        let urlHeight = urlLabel.fittingSize.height
        let top = (bounds.height - nameHeight - urlHeight) / 2
        nameLabel.frame = NSRect(x: textX, y: top, width: textWidth, height: nameHeight)
        urlLabel.frame = NSRect(x: textX, y: top + nameHeight, width: textWidth, height: urlHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        // The keyword on a small key.
        SettingsKeyChip.draw(ctx, in: chipRect, dark: dark)
    }
}

extension SiteSearchRowView: SettingsFindable {
    var rowID: String { "aere.siteSearchEditor.row.\(engine.keyword)" }
    var name: String { "\(engine.name) (\(engine.keyword))" }
    var searchText: String { "\(engine.keyword) \(engine.name)" }
    func showFound() { window?.makeFirstResponder(self) }
}

/// A small key with a thicker lower edge: a keyword, or a shortcut's keys.
enum SettingsKeyChip {
    static func draw(_ ctx: CGContext, in rect: CGRect, dark: Bool, face: AereTheme.Swatch = .settingsPaper, edge: AereTheme.Swatch = .settingsLine) {
        let key = rect.insetBy(dx: 0.7, dy: 0.7)
        ScribbleFlat.fill(ctx, CGPath(roundedRect: key, cornerWidth: 7, cornerHeight: 7, transform: nil), edge, dark: dark)
        let top = CGPath(roundedRect: CGRect(x: key.minX, y: key.minY, width: key.width, height: key.height - 2), cornerWidth: 7, cornerHeight: 7, transform: nil)
        ScribbleFlat.fill(ctx, top, face, dark: dark)
        ScribbleFlat.stroke(ctx, top, edge, width: ScribbleFlat.softLine, dark: dark)
    }
}

/// The keywords and the form under them, as a block of a group in Settings (its heading holds `restoreButton`).
final class SiteSearchEditorView: FlippedDrawnView, SettingsMeasured, NSTextFieldDelegate {
    private let hintRow = SettingsRowView(rowID: "aere.siteSearchEditor.hint", label: "Search one site with a keyword",
                                          notes: [SettingsText.note("Type a keyword in the Command Bar, then press Tab to search that site.")],
                                          tutorial: .searchKeywords)
    private(set) var restoreButton: ScribbleNSButton!
    private(set) var rows: [SiteSearchRowView] = []
    private let formTitle = ScribbleLabels.body("Add a site", size: 13, swatch: .ink, weight: .semibold)
    let keywordBox = ScribbleFieldBox(identifier: "aere.siteSearchEditor.keywordField", placeholder: "Keyword")
    let nameBox = ScribbleFieldBox(identifier: "aere.siteSearchEditor.nameField", placeholder: "Name")
    let urlBox = ScribbleFieldBox(identifier: "aere.siteSearchEditor.urlField",
                                  placeholder: "URL with %s for the search, e.g. https://example.com/search?q=%s")
    private(set) var saveButton: ScribbleNSButton!
    private(set) var cancelButton: ScribbleNSButton!
    let banner = ScribbleBanner(identifier: "aere.siteSearchEditor.message")
    /// The site being edited (nil: the form adds one).
    private(set) var editingID: UUID?
    private let keyed = KeyedItemList(markIdentifier: "aere.siteSearchEditor.focusMark")
    /// The form as Edit filled it in, and what was being typed for a new site before: that comes back afterwards.
    private var filled: [String] = []
    private var draft: [String] = []
    private var form: [String] {
        get { [keywordBox, nameBox, urlBox].map(\.field.stringValue) }
        set { for (box, text) in zip([keywordBox, nameBox, urlBox], newValue) { box.field.stringValue = text } }
    }
    private var observers: [NSObjectProtocol] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.siteSearchEditor", label: "Site Search")
        restoreButton = ScribbleNSButton.make("Restore Defaults", identifier: "aere.siteSearchEditor.restoreDefaults",
                                              target: self, action: #selector(restoreAction))
        saveButton = ScribbleNSButton.make("Add", identifier: "aere.siteSearchEditor.save", style: .primary, target: self,
                                           action: #selector(saveAction))
        cancelButton = ScribbleNSButton.make("Cancel", identifier: "aere.siteSearchEditor.cancel", target: self,
                                             action: #selector(cancelAction))
        cancelButton.isHidden = true
        for button in [restoreButton!, saveButton!, cancelButton!] { button.look = .flat }
        for box in [keywordBox, nameBox, urlBox] {
            // Return in any field saves (only Return: leaving a field must not try to save a half-typed site).
            box.field.cell?.sendsActionOnEndEditing = false
            box.field.target = self
            box.field.action = #selector(saveAction)
            box.field.delegate = self
        }
        [hintRow, formTitle, keywordBox, nameBox, urlBox, saveButton!, cancelButton!, banner].forEach(addSubview)
        observers.append(NotificationCenter.default.addObserver(forName: SiteSearchSettings.didChangeNotification, object: nil,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// Rebuilds the rows from the saved list.
    func refresh() {
        let engines = AereSettings.shared.siteSearch.engines
        if rows.map(\.engine) != engines {
            keyed.update {
                rows.forEach { $0.removeFromSuperview() }
                rows = engines.map(makeRow)
                rows.forEach { addSubview($0) }
                return rows
            }
        }
        if let editingID, AereSettings.shared.siteSearch.engine(id: editingID) == nil { endEditing() }
        settingsHeightChanged()
    }

    private func makeRow(_ engine: SiteSearchEngine) -> SiteSearchRowView {
        let row = SiteSearchRowView(engine: engine, target: self, edit: #selector(editAction(_:)), delete: #selector(deleteAction(_:)))
        row.onOpen = { [weak self] in self?.beginEditing(engine.id) }
        row.onDelete = { [weak self] in self?.delete(engine.id) }
        row.itemMenu = { [weak self] in
            ItemMenu(own: [.action(.init("Edit…", "aere.menu.siteSearch.edit") { self?.beginEditing(engine.id) })],
                     delete: [.init("Delete", "aere.menu.siteSearch.delete") { self?.delete(engine.id) }])
        }
        return row
    }

    // MARK: Actions

    @objc private func saveAction() {
        let problem = AereSettings.shared.siteSearch.save(keyword: keywordBox.field.stringValue, name: nameBox.field.stringValue,
                                                          template: urlBox.field.stringValue, replacing: editingID)
        if let problem {
            banner.message = problem.message
            showForm()
            return
        }
        let id = editingID
        if id == nil { draft = [] }
        endEditing()
        refresh()
        id.map { _ = keyed.focus($0.uuidString) }
    }

    @objc private func cancelAction() {
        let id = editingID
        endEditing()
        id.map { _ = keyed.focus($0.uuidString) }
    }

    @objc private func editAction(_ sender: ScribbleNSButton) {
        guard let row = rows.first(where: { $0.editButton === sender }) else { return }
        beginEditing(row.engine.id)
    }

    /// Puts the site in the form.
    private func beginEditing(_ id: UUID) {
        guard let engine = AereSettings.shared.siteSearch.engine(id: id) else { return }
        if editingID != nil, editingID != id, form != filled {
            banner.message = "Save or cancel your changes first."
            showForm()
            return
        }
        defer {
            window?.makeFirstResponder(keywordBox.field)
            showForm()
        }
        guard editingID != id else { return }
        if editingID == nil { draft = form }
        editingID = id
        filled = [engine.keyword, engine.name, engine.template]
        form = filled
        formTitle.stringValue = "Edit \(engine.name)"
        saveButton.title = "Save"
        saveButton.setAccessibilityLabel("Save")
        cancelButton.isHidden = false
        banner.message = nil
    }

    /// Brings the form and what is wrong with it into sight: it is under the list, at the end of a page that scrolls.
    private func showForm() {
        settingsHeightChanged()
        enclosing(AereSettingsTabsView.self)?.layoutSubtreeIfNeeded()
        let top = formTitle.frame.minY - 12
        scrollToVisible(NSRect(x: 0, y: top, width: bounds.width, height: bounds.height - top))
    }

    @objc private func deleteAction(_ sender: ScribbleNSButton) {
        guard let row = rows.first(where: { $0.deleteButton === sender }) else { return }
        delete(row.engine.id)
    }

    /// At once, with Undo.
    private func delete(_ id: UUID) {
        let searches = AereSettings.shared.siteSearch
        guard let engine = searches.remove(id: id) else { return refresh() }
        ItemUndoToast.show("Deleted the search keyword “\(engine.keyword)”", in: window,
                           failure: "“\(engine.keyword)” belongs to another site now, so it stays deleted") { searches.putBack(engine) }
    }

    @objc private func restoreAction() {
        let searches = AereSettings.shared.siteSearch
        guard let old = searches.restoreDefaults() else { return }
        ItemUndoToast.show("Put the default keywords back", in: window,
                           failure: "The keywords were changed since, so they stay as they are") { searches.undoRestoreDefaults(old) }
    }

    /// (2026-12-16) Esc in the form while a site is being edited does what Cancel does. (A new site being typed stays as it is.)
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard commandSelector == #selector(NSResponder.cancelOperation(_:)), editingID != nil else { return false }
        cancelAction()
        return true
    }

    private func endEditing() {
        editingID = nil
        form = draft.isEmpty ? ["", "", ""] : draft
        draft = []
        formTitle.stringValue = "Add a site"
        saveButton.title = "Add"
        saveButton.setAccessibilityLabel("Add")
        cancelButton.isHidden = true
        banner.message = nil
        settingsHeightChanged()
    }

    // MARK: Layout and drawing

    func height(forWidth width: CGFloat) -> CGFloat { plan(width: width, apply: false) }

    override func layout() {
        super.layout()
        _ = plan(width: bounds.width, apply: true)
        needsDisplay = true
    }

    private func plan(width: CGFloat, apply: Bool) -> CGFloat {
        let x = SettingsMetrics.rowInset, inner = width - 2 * x
        func put(_ view: NSView, _ frame: NSRect) { if apply { view.frame = frame } }
        var y = hintRow.height(forWidth: width)
        put(hintRow, NSRect(x: 0, y: 0, width: width, height: y))
        for row in rows {
            put(row, NSRect(x: x - SiteSearchRowView.inset, y: y, width: inner + 2 * SiteSearchRowView.inset, height: SiteSearchRowView.height))
            y += SiteSearchRowView.height
        }
        y += 12
        let titleHeight = ceil(formTitle.fittingSize.height)
        put(formTitle, NSRect(x: x, y: y, width: inner, height: titleHeight))
        y += titleHeight + 6
        put(keywordBox, NSRect(x: x, y: y, width: 110, height: 36))
        put(nameBox, NSRect(x: x + 120, y: y, width: inner - 120, height: 36))
        y += 36 + 8
        put(urlBox, NSRect(x: x, y: y, width: inner, height: 36))
        y += 36 + 10
        let height = ScribbleNSButton.flatHeight
        let saveWidth = max(76, saveButton.intrinsicContentSize.width)
        put(saveButton, NSRect(x: x, y: y, width: saveWidth, height: height))
        put(cancelButton, NSRect(x: x + saveWidth + 8, y: y, width: cancelButton.intrinsicContentSize.width, height: height))
        y += height + 12
        if !banner.isHidden {
            let height = banner.height(forWidth: inner)
            put(banner, NSRect(x: x, y: y, width: inner, height: height))
            y += height + 10
        }
        return y
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(AereTheme.Swatch.settingsLine.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        for y in rows.map(\.frame.minY) + [(rows.last?.frame ?? hintRow.frame).maxY] {
            ctx.fill(CGRect(x: 0, y: y - SettingsMetrics.separator / 2, width: bounds.width, height: SettingsMetrics.separator))
        }
    }
}
