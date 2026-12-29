//
//  WorkspaceCards.swift
//  Aere Browser
//
//  The overlay cards for M4: Space editor, profile switcher, profiles manager, archive drawer and the
//  rename card (folders). Each is an OverlayCardView (an in-window Scribble card) made of AppKit controls
//  with stable `aere.*` identifiers; the window controller fills them in and handles their callbacks.
//

import AppKit
import SwiftUI

// MARK: - Shared pieces

/// A row of Scribble chip buttons (Space themes, profiles). One is circled in red.
final class ChipRowView: NSView {
    private(set) var chips: [ScribbleNSButton] = []
    var onSelect: ((Int) -> Void)?

    init(identifier: String, label: String) {
        super.init(frame: .zero)
        ScribbleLabels.identify(self, identifier, label: label)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    func setChips(_ items: [(title: String, identifier: String, face: AereTheme.Swatch?, label: AereTheme.Swatch?)]) {
        chips.forEach { $0.removeFromSuperview() }
        chips = items.enumerated().map { index, item in
            let chip = ScribbleNSButton.make(item.title, identifier: item.identifier, target: self,
                                             action: #selector(chipClicked(_:)))
            chip.look = .card
            chip.tag = index
            chip.faceSwatch = item.face
            chip.labelSwatch = item.label
            chip.setAccessibilityValue("")
            addSubview(chip)
            return chip
        }
        needsLayout = true
    }

    func select(_ index: Int?) {
        for (i, chip) in chips.enumerated() {
            chip.isCircled = i == index
            chip.setAccessibilityValue(i == index ? "selected" : "")
        }
    }

    @objc private func chipClicked(_ sender: NSButton) {
        select(sender.tag)
        onSelect?(sender.tag)
    }

    /// Height when wrapped into `width`.
    func height(forWidth width: CGFloat) -> CGFloat {
        layoutChips(width: width, apply: false)
    }

    @discardableResult
    private func layoutChips(width: CGFloat, apply: Bool) -> CGFloat {
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for chip in chips {
            let size = chip.intrinsicContentSize
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + 6
                rowHeight = 0
            }
            if apply { chip.frame = NSRect(x: x, y: y, width: size.width, height: size.height) }
            x += size.width + 6
            rowHeight = max(rowHeight, size.height)
        }
        return chips.isEmpty ? 0 : y + rowHeight
    }

    override func layout() {
        super.layout()
        layoutChips(width: bounds.width, apply: true)
    }
}

/// Small caption above a group of controls.
private func caption(_ text: String) -> NSTextField {
    ScribbleLabels.body(text, size: 11.5, swatch: .inkSecondary, weight: .semibold)
}

// MARK: - Space editor

/// New Space / Edit Space: name, theme, profile. `aere.spaceEditorPopover`.
final class SpaceEditorCard: OverlayCardView, ErrorLabelCard {
    struct Result {
        var name: String
        var theme: SpaceTheme
        var profileID: UUID
        /// A theme chip was pressed (so a custom colour blend gives way to it).
        var choseTheme = false
        /// (2026-12-10) The chosen icon (an emoji or `sf:<symbol>`), nil for the plain dot.
        var icon: String?
    }

    let nameBox = ScribbleFieldBox(identifier: "aere.spaceNameInput", placeholder: "Space name")
    let themeRow = ChipRowView(identifier: "aere.spaceThemePicker", label: "Theme")
    let profileRow = ChipRowView(identifier: "aere.spaceProfilePicker", label: "Profile")
    private let themeCaption = caption("Colour")
    private let iconCaption = caption("Icon")
    /// (2026-12-10) Type or paste one emoji (⌃⌘Space opens the system Character Viewer); empty = no emoji.
    let iconField = ScribbleFieldBox(identifier: "aere.spaceIconEmojiField", placeholder: "Emoji")
    let iconGrid = SpaceIconGridView()
    private(set) var iconClearButton: ScribbleNSButton!
    private var chosenSymbol: String?
    private let profileCaption = caption("Profile")
    let errorLabel = ScribbleLabels.body("", size: 11.5, swatch: .warningText)
    private(set) var saveButton: ScribbleNSButton!
    private(set) var cancelButton: ScribbleNSButton!
    private(set) var deleteButton: ScribbleNSButton?

    private let profiles: [(id: UUID, name: String)]
    private(set) var theme: SpaceTheme
    private(set) var profileID: UUID
    private var choseTheme = false
    var onSave: ((Result) -> Void)?
    var onDelete: (() -> Void)?
    /// (Space colour) "Custom…": save, then open the colour picker.
    var onCustomColour: ((Result) -> Void)?

    init(title: String, name: String, theme: SpaceTheme, hasCustomColour: Bool = false, icon: String? = nil,
         profileID: UUID, profiles: [(id: UUID, name: String)], canDelete: Bool) {
        self.profiles = profiles
        self.theme = theme
        self.profileID = profileID
        super.init(identifier: "aere.spaceEditorPopover", title: title)
        nameBox.field.stringValue = name
        nameBox.field.delegate = self
        ScribbleLabels.identify(errorLabel, "aere.spaceEditorError")
        errorLabel.isHidden = true

        themeRow.setChips(SpaceTheme.allCases.map {
            ($0.displayName, "aere.spaceThemeOption.\($0.rawValue)", $0.face, $0.label)
        } + [("Custom…", "aere.spaceThemeOption.custom", nil, nil)])
        themeRow.select(hasCustomColour ? SpaceTheme.allCases.count : SpaceTheme.allCases.firstIndex(of: theme))
        themeRow.onSelect = { [weak self] index in
            guard let self else { return }
            guard SpaceTheme.allCases.indices.contains(index) else {
                // Not with text in the icon field that isn't an emoji: saving it would clear the Space's icon.
                guard self.iconChoice.valid else {
                    self.showError("The icon must be a single emoji, or pick a symbol.")
                    return
                }
                self.onCustomColour?(self.result)
                return
            }
            self.theme = SpaceTheme.allCases[index]
            self.choseTheme = true
        }

        iconField.field.delegate = self
        if let icon {
            if let symbol = SpaceIcon.symbolName(of: icon) {
                chosenSymbol = symbol
                iconGrid.selected = symbol
            } else {
                iconField.field.stringValue = icon
            }
        }
        iconGrid.onChoose = { [weak self] symbol in
            guard let self else { return }
            self.chosenSymbol = symbol
            self.iconGrid.selected = symbol
            self.iconField.field.stringValue = ""
        }
        iconClearButton = .make("Dot", identifier: "aere.spaceIconClear", target: self, action: #selector(clearIconClicked))

        profileRow.setChips(profiles.map { ($0.name, "aere.spaceProfileOption.\($0.name)", nil, nil) })
        profileRow.select(profiles.firstIndex { $0.id == profileID })
        profileRow.onSelect = { [weak self] index in
            guard let self else { return }
            self.profileID = self.profiles[index].id
        }

        saveButton = .make("Save", identifier: "aere.spaceSaveButton", style: .primary, target: self,
                           action: #selector(saveClicked))
        cancelButton = .make("Cancel", identifier: "aere.spaceCancelButton", target: self, action: #selector(cancelClicked))
        if canDelete {
            deleteButton = .make("Delete Space", identifier: "aere.spaceDeleteButton", target: self,
                                 action: #selector(deleteClicked))
        }
        onSubmit = { [weak self] in self?.saveClicked() }
        [nameBox, themeCaption, themeRow, iconCaption, iconField, iconClearButton, iconGrid, profileCaption, profileRow,
         errorLabel, saveButton, cancelButton].forEach(addSubview)
        if let deleteButton { addSubview(deleteButton) }
        focus(nameBox.field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The icon the fields hold: a typed emoji wins over a chosen symbol; nil for none. `valid` is false for text that
    /// is not exactly one emoji.
    private var iconChoice: (value: String?, valid: Bool) {
        let typed = iconField.field.stringValue
        if !Workspace.cleanedName(typed).isEmpty {
            let cleaned = SpaceIcon.clean(typed)
            return (cleaned, cleaned != nil)
        }
        return (chosenSymbol.map(SpaceIcon.symbolValue), true)
    }

    private var result: Result {
        Result(name: nameBox.field.stringValue, theme: theme, profileID: profileID, choseTheme: choseTheme,
               icon: iconChoice.value)
    }

    @objc private func saveClicked() {
        guard iconChoice.valid else {
            showError("The icon must be a single emoji, or pick a symbol.")
            return
        }
        onSave?(result)
    }

    @objc private func clearIconClicked() {
        chosenSymbol = nil
        iconGrid.selected = nil
        iconField.field.stringValue = ""
    }

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSTextField) === iconField.field else { return }
        // Typing an emoji replaces a chosen symbol.
        if !iconField.field.stringValue.isEmpty { chosenSymbol = nil; iconGrid.selected = nil }
    }

    @objc private func cancelClicked() { onCancel?() }
    @objc private func deleteClicked() { onDelete?() }

    private let width: CGFloat = 340

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let inner = width - 2 * Self.padding - AereTheme.shadowOffset - 2
        var h: CGFloat = 16 + titleLabel.fittingSize.height + 14
        h += 38 + 14 + 18 + themeRow.height(forWidth: inner) + 12 + 18 + 34 + 6 + SpaceIconGridView.height + 12
        h += 18 + profileRow.height(forWidth: inner) + 14
        if !errorLabel.isHidden { h += 22 }
        h += 36 + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        var y = r.minY
        nameBox.frame = NSRect(x: r.minX, y: y, width: r.width, height: 38)
        y += 38 + 14
        themeCaption.frame = NSRect(x: r.minX, y: y, width: r.width, height: 16)
        y += 18
        let themeHeight = themeRow.height(forWidth: r.width)
        themeRow.frame = NSRect(x: r.minX, y: y, width: r.width, height: themeHeight)
        y += themeHeight + 12
        iconCaption.frame = NSRect(x: r.minX, y: y, width: r.width, height: 16)
        y += 18
        iconField.frame = NSRect(x: r.minX, y: y, width: 84, height: 34)
        let clear = iconClearButton.intrinsicContentSize
        iconClearButton.frame = NSRect(x: iconField.frame.maxX + 10, y: y + (34 - clear.height) / 2, width: clear.width,
                                       height: clear.height)
        y += 34 + 6
        iconGrid.frame = NSRect(x: r.minX, y: y, width: r.width, height: SpaceIconGridView.height)
        y += SpaceIconGridView.height + 12
        profileCaption.frame = NSRect(x: r.minX, y: y, width: r.width, height: 16)
        y += 18
        let profileHeight = profileRow.height(forWidth: r.width)
        profileRow.frame = NSRect(x: r.minX, y: y, width: r.width, height: profileHeight)
        y += profileHeight + 14
        if !errorLabel.isHidden {
            errorLabel.frame = NSRect(x: r.minX, y: y, width: r.width, height: 18)
            y += 22
        }
        let save = saveButton.intrinsicContentSize, cancel = cancelButton.intrinsicContentSize
        saveButton.frame = NSRect(x: r.maxX - save.width, y: y, width: save.width, height: save.height)
        cancelButton.frame = NSRect(x: saveButton.frame.minX - 8 - cancel.width, y: y, width: cancel.width,
                                    height: cancel.height)
        if let deleteButton {
            let size = deleteButton.intrinsicContentSize
            deleteButton.frame = NSRect(x: r.minX, y: y, width: size.width, height: size.height)
        }
    }
}

// MARK: - Profile switcher

/// Opened from the footer profile selector: switch profile (jumps to that profile's first Space), manage
/// profiles, or open an incognito window. `aere.profileSwitcher`.
final class ProfileSwitcherCard: OverlayCardView {
    let profileRow = ChipRowView(identifier: "aere.profileOptions", label: "Profiles")
    private(set) var newProfileButton: ScribbleNSButton!
    private(set) var manageButton: ScribbleNSButton!
    private(set) var incognitoButton: ScribbleNSButton!
    private let profiles: [(id: UUID, name: String)]
    var onSelectProfile: ((UUID) -> Void)?
    var onNewProfile: (() -> Void)?
    var onManage: (() -> Void)?
    var onIncognito: (() -> Void)?

    init(profiles: [(id: UUID, name: String)], currentProfileID: UUID?) {
        self.profiles = profiles
        super.init(identifier: "aere.profileSwitcher", title: "Profiles")
        profileRow.setChips(profiles.map { ($0.name, "aere.profileOption.\($0.name)", nil, nil) })
        profileRow.select(profiles.firstIndex { $0.id == currentProfileID })
        profileRow.onSelect = { [weak self] index in
            guard let self else { return }
            self.onSelectProfile?(self.profiles[index].id)
        }
        newProfileButton = .make("New Profile…", identifier: "aere.switcherNewProfileButton", target: self,
                                 action: #selector(newProfileClicked))
        manageButton = .make("Manage Profiles…", identifier: "aere.manageProfilesButton", target: self,
                             action: #selector(manageClicked))
        incognitoButton = .make("New Private Window", identifier: "aere.newIncognitoWindowButton", target: self,
                                action: #selector(incognitoClicked))
        [profileRow, newProfileButton, manageButton, incognitoButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func newProfileClicked() { onNewProfile?() }
    @objc private func manageClicked() { onManage?() }
    @objc private func incognitoClicked() { onIncognito?() }

    private let width: CGFloat = 300

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let inner = width - 2 * Self.padding - AereTheme.shadowOffset - 2
        let buttons = newProfileButton.intrinsicContentSize.height + 8 + manageButton.intrinsicContentSize.height + 8
            + incognitoButton.intrinsicContentSize.height
        let h = 16 + titleLabel.fittingSize.height + 14 + profileRow.height(forWidth: inner) + 14 + buttons
            + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        var y = r.minY
        let rowHeight = profileRow.height(forWidth: r.width)
        profileRow.frame = NSRect(x: r.minX, y: y, width: r.width, height: rowHeight)
        y += rowHeight + 14
        for button in [newProfileButton!, manageButton!, incognitoButton!] {
            let size = button.intrinsicContentSize
            button.frame = NSRect(x: r.minX, y: y, width: min(r.width, size.width), height: size.height)
            y += size.height + 8
        }
    }
}

// MARK: - Profiles manager

/// Create, rename and delete profiles. `aere.profilesManagerSheet`. Deleting asks at the button, because it removes the
/// profile's cookies and storage from disk.
final class ProfilesManagerCard: OverlayCardView, ErrorLabelCard {
    struct Row {
        let id: UUID
        let name: String
        let spaceCount: Int
        let canDelete: Bool

        /// What goes and what stays: see `Workspace.deleteProfile`. It names the big things and says it isn't all of them;
        /// chats stay in the agents' own history.
        var deleteQuestion: String {
            let spaces = switch spaceCount {
            case 0: "its tabs"
            case 1: "its Space with its tabs"
            default: "its \(spaceCount) Spaces with their tabs"
            }
            return "Delete the profile “\(name)”? Everything in it goes for good, including \(spaces), notes and Sketchbooks, "
                + "agent projects and artifacts, captures, history, passwords, extensions, web apps and website data. "
                + "Files you downloaded, project folders and your agents' own chat history stay."
        }
    }

    let nameBox = ScribbleFieldBox(identifier: "aere.profileNameInput", placeholder: "New profile name")
    let errorLabel = ScribbleLabels.body("", size: 11.5, swatch: .warningText)
    private let list = FlippedView()
    private let keyed = KeyedItemList(markIdentifier: "aere.profiles.focusMark")
    private(set) var addButton: ScribbleNSButton!
    private(set) var saveButton: ScribbleNSButton!
    private(set) var incognitoButton: ScribbleNSButton!
    private(set) var doneButton: ScribbleNSButton!
    private var rows: [Row] = []
    private var rowViews: [(view: KeyedItemView, label: NSTextField, detail: NSTextField, rename: ScribbleNSButton, delete: ScribbleNSButton?)] = []
    private var renamingID: UUID?
    /// What was typed for a new profile before Rename took the field: it comes back afterwards.
    private var draft = ""

    var onCreate: ((String) -> Void)?
    var onRename: ((UUID, String) -> Void)?
    var onDelete: ((UUID) -> Void)?
    var onIncognito: (() -> Void)?

    init(rows: [Row]) {
        super.init(identifier: "aere.profilesManagerSheet", title: "Profiles")
        nameBox.field.delegate = self
        ScribbleLabels.identify(errorLabel, "aere.profileManagerError")
        errorLabel.isHidden = true
        addButton = .make("Add Profile", identifier: "aere.newProfileButton", style: .primary, target: self,
                          action: #selector(addClicked))
        saveButton = .make("Rename", identifier: "aere.profileSaveButton", style: .primary, target: self,
                           action: #selector(saveClicked))
        saveButton.isHidden = true
        incognitoButton = .make("New Private Window", identifier: "aere.newIncognitoButton", target: self,
                                action: #selector(incognitoClicked))
        doneButton = .make("Done", identifier: "aere.profilesDoneButton", target: self, action: #selector(doneClicked))
        onSubmit = { [weak self] in
            guard let self else { return }
            if self.renamingID != nil { self.saveClicked() } else { self.addClicked() }
        }
        [list, nameBox, errorLabel, addButton, saveButton, incognitoButton, doneButton].forEach(addSubview)
        keyed.onEscape = { [weak self] in self?.onCancel?() }
        setRows(rows)
        focus(nameBox.field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// `keepsRename`: another profile changed, so a rename being typed goes on.
    func setRows(_ rows: [Row], keepsRename: Bool = false) {
        self.rows = rows
        keyed.update {
            makeRows()
            return rowViews.map(\.view)
        }
        if let id = renamingID, !keepsRename || !rows.contains(where: { $0.id == id }) {
            endRename()
            keyed.focus(id.uuidString)
        }
        needsLayout = true
    }

    /// (2026-12-16) What the form said ("… is already taken.") goes with the rename.
    private func endRename() {
        showError(nil)
        renamingID = nil
        nameBox.field.stringValue = draft
        draft = ""
        saveButton.isHidden = true
        addButton.isHidden = false
        needsLayout = true
    }

    private func makeRows() {
        list.subviews.forEach { $0.removeFromSuperview() }
        rowViews = rows.map { row in
            let view = KeyedItemView(itemID: row.id.uuidString)
            view.onRename = { [weak self] in self?.beginRename(row.id) }
            if row.canDelete { view.onDelete = { [weak self] in self?.askDelete(row.id) } }
            view.itemMenu = { [weak self] in
                ItemMenu(rename: .init("Rename…", "aere.menu.renameProfile") { self?.beginRename(row.id) },
                         delete: row.canDelete ? [.init("Delete…", "aere.menu.deleteProfile") { self?.askDelete(row.id) }] : [])
            }
            let label = ScribbleLabels.body(row.name, size: 14, swatch: .ink, weight: .semibold)
            ScribbleLabels.identify(label, "aere.profileRow.\(row.name)", label: row.name)
            label.setAccessibilityElement(true)
            let detail = ScribbleLabels.body(row.spaceCount == 1 ? "1 Space" : "\(row.spaceCount) Spaces", size: 11.5)
            let rename = ScribbleNSButton.make("Rename", identifier: "aere.renameProfileButton.\(row.name)", target: self,
                                               action: #selector(renameClicked(_:)))
            var delete: ScribbleNSButton?
            if row.canDelete {
                let button = ScribbleNSButton.make("Delete…", identifier: "aere.deleteProfileButton.\(row.name)", target: self,
                                                   action: #selector(deleteClicked(_:)))
                delete = button
            }
            [label, detail, rename].forEach(view.addSubview)
            if let delete { view.addSubview(delete) }
            list.addSubview(view)
            return (view, label, detail, rename, delete)
        }
    }

    @objc private func addClicked() { onCreate?(nameBox.field.stringValue) }

    @objc private func saveClicked() {
        guard let renamingID else { return }
        onRename?(renamingID, nameBox.field.stringValue)
    }

    private func id(of sender: NSView) -> UUID? { (sender.superview as? KeyedItemView).flatMap { UUID(uuidString: $0.itemID) } }

    @objc private func renameClicked(_ sender: NSButton) { id(of: sender).map(beginRename) }

    private func beginRename(_ id: UUID) {
        guard let row = rows.first(where: { $0.id == id }) else { return }
        if renamingID == nil { draft = nameBox.field.stringValue }
        showError(nil)
        renamingID = id
        nameBox.field.stringValue = row.name
        saveButton.isHidden = false
        addButton.isHidden = true
        needsLayout = true
        focus(nameBox.field)
    }

    /// Esc while a profile is renamed keeps its name, and the card.
    override func leaveForm() -> Bool {
        guard let id = renamingID else { return false }
        endRename()
        keyed.focus(id.uuidString)
        return true
    }

    @objc private func deleteClicked(_ sender: NSButton) { id(of: sender).map(askDelete) }

    private func askDelete(_ id: UUID) {
        guard let row = rows.first(where: { $0.id == id }), let button = rowViews.first(where: { $0.view.itemID == id.uuidString })?.delete else { return }
        showError(nil)
        ItemDeleteConfirm.ask(row.deleteQuestion, identifier: "aere.profileDeleteAsk", at: button) { [weak self] in
            guard let self, self.rows.contains(where: { $0.id == row.id }) else { return }
            self.onDelete?(row.id)
        }
    }

    @objc private func incognitoClicked() { onIncognito?() }
    @objc private func doneClicked() { onCancel?() }

    private let width: CGFloat = 400
    private let rowHeight: CGFloat = 40

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        var h = 16 + titleLabel.fittingSize.height + 14
        h += CGFloat(rows.count) * rowHeight + 12 + 38 + 10
        if !errorLabel.isHidden { h += 22 }
        h += 36 + 14 + 36 + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        var y = r.minY
        list.frame = NSRect(x: r.minX, y: y, width: r.width, height: CGFloat(rows.count) * rowHeight)
        for (index, view) in rowViews.enumerated() {
            view.view.frame = NSRect(x: 0, y: CGFloat(index) * rowHeight, width: r.width, height: rowHeight)
            let top: CGFloat = 0
            var right = r.width - 4
            if let delete = view.delete {
                let size = delete.intrinsicContentSize
                delete.frame = NSRect(x: right - size.width, y: top + 2, width: size.width, height: size.height)
                right = delete.frame.minX - 6
            }
            let renameSize = view.rename.intrinsicContentSize
            view.rename.frame = NSRect(x: right - renameSize.width, y: top + 2, width: renameSize.width,
                                       height: renameSize.height)
            let textWidth = view.rename.frame.minX - 8
            view.label.frame = NSRect(x: 8, y: top + 2, width: textWidth - 8, height: 18)
            view.detail.frame = NSRect(x: 8, y: top + 20, width: textWidth - 8, height: 16)
        }
        y += list.frame.height + 12
        let primary = addButton.isHidden ? saveButton! : addButton!
        let primarySize = primary.intrinsicContentSize
        nameBox.frame = NSRect(x: r.minX, y: y, width: r.width - primarySize.width - 8, height: 38)
        primary.frame = NSRect(x: r.maxX - primarySize.width, y: y + 2, width: primarySize.width, height: primarySize.height)
        y += 38 + 10
        if !errorLabel.isHidden {
            errorLabel.frame = NSRect(x: r.minX, y: y, width: r.width, height: 18)
            y += 22
        }
        let incognitoSize = incognitoButton.intrinsicContentSize
        incognitoButton.frame = NSRect(x: r.minX, y: y + 14, width: incognitoSize.width, height: incognitoSize.height)
        let doneSize = doneButton.intrinsicContentSize
        doneButton.frame = NSRect(x: r.maxX - doneSize.width, y: y + 14, width: doneSize.width, height: doneSize.height)
    }
}

// MARK: - Rename

/// One text field + Save (folders). `aere.renameCard`.
final class RenameCard: OverlayCardView, ErrorLabelCard {
    let nameBox: ScribbleFieldBox
    let errorLabel = ScribbleLabels.body("", size: 11.5, swatch: .warningText)
    private(set) var saveButton: ScribbleNSButton!
    var onSave: ((String) -> Void)?

    init(title: String, name: String) {
        nameBox = ScribbleFieldBox(identifier: "aere.renameInput", placeholder: "Name")
        super.init(identifier: "aere.renameCard", title: title)
        nameBox.field.stringValue = name
        nameBox.field.delegate = self
        errorLabel.isHidden = true
        saveButton = .make("Save", identifier: "aere.renameSaveButton", style: .primary, target: self,
                           action: #selector(saveClicked))
        onSubmit = { [weak self] in self?.saveClicked() }
        [nameBox, errorLabel, saveButton].forEach(addSubview)
        focus(nameBox.field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func saveClicked() { onSave?(nameBox.field.stringValue) }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let h = 16 + titleLabel.fittingSize.height + 14 + 38 + (errorLabel.isHidden ? 0 : 22) + Self.padding
            + AereTheme.shadowOffset + 2
        return NSSize(width: min(320, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        let save = saveButton.intrinsicContentSize
        nameBox.frame = NSRect(x: r.minX, y: r.minY, width: r.width - save.width - 8, height: 38)
        saveButton.frame = NSRect(x: r.maxX - save.width, y: r.minY + 2, width: save.width, height: save.height)
        errorLabel.frame = NSRect(x: r.minX, y: r.minY + 42, width: r.width, height: 18)
    }
}

// MARK: - New menu (+) and New Profile

/// (Separate profiles) What the sidebar's + offers: a new Space, or a new Profile. `aere.newMenuCard`; the items are
/// `aere.menu.newSpace` and `aere.menu.newProfile`. An in-window card rather than an `NSMenu`, so tests press the same
/// buttons a person does.
/// (2026-12-13) It also holds what left the sidebar footer: Archived Tabs, Downloads and Switch Profile….
final class NewMenuCard: OverlayCardView {
    private(set) var spaceButton: ScribbleNSButton!
    private(set) var profileButton: ScribbleNSButton!
    private(set) var sharedButton: ScribbleNSButton!
    /// (Project Spaces, Front door; Agents redesign PR 3) "New Project…".
    private(set) var projectButton: ScribbleNSButton!
    var onNewProject: (() -> Void)?
    /// (2026-12-13 footer redesign) What left the footer: Archived Tabs, Downloads (shown in the footer only while
    /// something downloads) and the profile switcher (the profile pill).
    private(set) var archiveButton: ScribbleNSButton!
    private(set) var downloadsButton: ScribbleNSButton!
    private(set) var switchProfileButton: ScribbleNSButton!
    var onNewSpace: (() -> Void)?
    var onNewProfile: (() -> Void)?
    /// (2026-12-10) "Open Shared Space…": add a Space from a file shared by Aere.
    var onOpenShared: (() -> Void)?
    var onShowArchive: (() -> Void)?
    var onShowDownloads: (() -> Void)?
    var onSwitchProfile: (() -> Void)?
    /// The rows top to bottom, in two groups with a line between them.
    private var groups: [[ScribbleNSButton]] = []
    private static let groupGap: CGFloat = 13

    init() {
        super.init(identifier: "aere.newMenuCard", title: "Spaces & More")
        spaceButton = .row("New Space", icon: .plus, identifier: "aere.menu.newSpace", target: self, action: #selector(spaceClicked))
        profileButton = .row("New Profile…", icon: .person, identifier: "aere.menu.newProfile", target: self,
                              action: #selector(profileClicked))
        sharedButton = .row("Open Shared Space…", icon: .link, identifier: "aere.menu.openSharedSpace", target: self,
                             action: #selector(sharedClicked))
        projectButton = .row("New Project…", icon: .folder, identifier: "aere.menu.newProject", target: self,
                              action: #selector(projectClicked))
        archiveButton = .row("Archived Tabs", icon: .archive, identifier: "aere.menu.archivedTabs", target: self,
                              action: #selector(archiveClicked))
        downloadsButton = .row("Downloads", icon: .download, identifier: "aere.menu.downloads", target: self,
                                action: #selector(downloadsClicked))
        switchProfileButton = .row("Switch Profile…", icon: .person, identifier: "aere.menu.switchProfile", target: self,
                                    action: #selector(switchProfileClicked))
        groups = [[spaceButton, projectButton, profileButton, sharedButton], [archiveButton, downloadsButton, switchProfileButton]]
        groups.joined().forEach(addSubview)
        showsTitle = false
        focus(self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // (#656) The + used to open the Space editor with one press: Return (or Enter) on the card still does, so the old
    // muscle memory costs one key. Esc closes the card (OverlayCardView.cancelOperation).
    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { onNewSpace?() } else { super.keyDown(with: event) }
    }

    @objc private func spaceClicked() { onNewSpace?() }
    @objc private func profileClicked() { onNewProfile?() }
    @objc private func sharedClicked() { onOpenShared?() }
    @objc private func projectClicked() { onNewProject?() }
    @objc private func archiveClicked() { onShowArchive?() }
    @objc private func downloadsClicked() { onShowDownloads?() }
    @objc private func switchProfileClicked() { onSwitchProfile?() }

    private static let width: CGFloat = 236
    private static let pad: CGFloat = 8

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let rows = CGFloat(groups.joined().count) * ScribbleNSButton.solidHeight
        return NSSize(width: min(Self.width, maxWidth), height: 2 * Self.pad + rows + Self.groupGap + AereTheme.shadowOffset + 2)
    }

    /// Where the line between the groups is.
    private var lineY: CGFloat { faceRect.minY + Self.pad + CGFloat(groups[0].count) * ScribbleNSButton.solidHeight + Self.groupGap / 2 }

    override func layout() {
        super.layout()
        let face = faceRect, x = face.minX + Self.pad + 9, width = face.width - 2 * Self.pad - 18
        ScribbleButtonRow.stack(groups[0], x: x, width: width, top: face.minY + Self.pad)
        ScribbleButtonRow.stack(groups[1], x: x, width: width, top: lineY + Self.groupGap / 2)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let line = CGMutablePath()
        ScribblePen.stroke(line, CGPoint(x: faceRect.minX + 17, y: lineY), CGPoint(x: faceRect.maxX - 17, y: lineY),
                           seed: AereTheme.seed(for: "aere.newMenuCard.line"), wobble: 0.3)
        ScribbleFlat.stroke(ctx, line, .rule, width: AereTheme.hairline, dark: AereTheme.Swatch.isDark(effectiveAppearance))
    }
}

/// (Separate profiles) Names a new profile. It shares nothing with the others: its own cookies and website data,
/// history, passwords, addresses, Easels, Notes, archive, extensions. `aere.newProfileCard`.
final class NewProfileCard: OverlayCardView, ErrorLabelCard {
    let nameBox = ScribbleFieldBox(identifier: "aere.newProfileNameInput", placeholder: "Profile name")
    let errorLabel = ScribbleLabels.body("", size: 11.5, swatch: .warningText)
    private let note = ScribbleLabels.body("Shares nothing with your other profiles.",
                                           size: 11.5)
    private(set) var createButton: ScribbleNSButton!
    private(set) var cancelButton: ScribbleNSButton!
    var onCreate: ((String) -> Void)?

    init() {
        super.init(identifier: "aere.newProfileCard", title: "New Profile")
        nameBox.field.delegate = self
        ScribbleLabels.identify(errorLabel, "aere.newProfileError")
        errorLabel.isHidden = true
        ScribbleLabels.identify(note, "aere.newProfileNote")
        note.lineBreakMode = .byWordWrapping
        note.maximumNumberOfLines = 3
        createButton = .make("Create", identifier: "aere.newProfileCreateButton", style: .primary, target: self,
                             action: #selector(createClicked))
        cancelButton = .make("Cancel", identifier: "aere.newProfileCancelButton", target: self, action: #selector(cancelClicked))
        onSubmit = { [weak self] in self?.createClicked() }
        [nameBox, note, errorLabel, createButton, cancelButton].forEach(addSubview)
        focus(nameBox.field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func createClicked() { onCreate?(nameBox.field.stringValue) }
    @objc private func cancelClicked() { onCancel?() }

    private let width: CGFloat = 340

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        var h: CGFloat = 16 + titleLabel.fittingSize.height + 14 + 38 + 10 + 16 + 8
        if !errorLabel.isHidden { h += 22 }
        h += 36 + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        var y = r.minY
        nameBox.frame = NSRect(x: r.minX, y: y, width: r.width, height: 38)
        y += 38 + 10
        note.frame = NSRect(x: r.minX, y: y, width: r.width, height: 16)
        y += 16 + 8
        if !errorLabel.isHidden {
            errorLabel.frame = NSRect(x: r.minX, y: y, width: r.width, height: 18)
            y += 22
        }
        let create = createButton.intrinsicContentSize, cancel = cancelButton.intrinsicContentSize
        createButton.frame = NSRect(x: r.maxX - create.width, y: y, width: create.width, height: create.height)
        cancelButton.frame = NSRect(x: createButton.frame.minX - 8 - cancel.width, y: y, width: cancel.width,
                                    height: cancel.height)
    }
}

/// (Playtest 2026-12-12) "Delete <Space>?" — Delete Space (the Space dot's menu, the Space editor) asks first when the
/// Space holds anything, since its tabs, pinned tabs, folders, notes and Sketchbooks go with it for good; an empty Space
/// is deleted at once. `aere.spaceDeleteCard`; buttons `aere.spaceDeleteConfirm`
/// / `aere.spaceDeleteCancel`.
final class SpaceDeleteCard: OverlayCardView {
    private let message: NSTextField
    private(set) var deleteButton: ScribbleNSButton!
    private(set) var cancelButton: ScribbleNSButton!
    var onDelete: (() -> Void)?

    /// `isSynced`: the person's other Macs lose it too, with what only they have in it.
    init(name: String, isEmpty: Bool, isSynced: Bool) {
        let what = isEmpty ? "“\(name)” is empty\(isSynced ? " on this Mac" : ""). It goes with its colour and settings"
            : "“\(name)” and everything in it (its tabs, pinned tabs, folders, notes and Sketchbooks) will be deleted"
        message = ScribbleLabels.body("\(what)\(isSynced ? ", here and on your other Macs" : ""). This can’t be undone.", size: 12.5)
        message.maximumNumberOfLines = 5
        message.lineBreakMode = .byWordWrapping
        super.init(identifier: "aere.spaceDeleteCard", title: "Delete Space?")
        deleteButton = .make("Delete", identifier: "aere.spaceDeleteConfirm", style: .primary, target: self,
                             action: #selector(deleteClicked))
        cancelButton = .make("Cancel", identifier: "aere.spaceDeleteCancel", target: self, action: #selector(cancelClicked))
        [message, deleteButton, cancelButton].forEach(addSubview)
        focus(self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var acceptsFirstResponder: Bool { true }

    @objc private func deleteClicked() { onDelete?() }
    @objc private func cancelClicked() { onCancel?() }

    private let width: CGFloat = 340

    private var messageHeight: CGFloat {
        let textWidth = width - 2 * Self.padding - AereTheme.shadowOffset - 2
        return ceil(message.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: textWidth, height: 200)).height ?? 32)
    }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let h = 16 + titleLabel.fittingSize.height + 14 + messageHeight + 16 + 34 + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        message.frame = NSRect(x: r.minX, y: r.minY, width: r.width, height: messageHeight)
        let y = message.frame.maxY + 16
        let delete = deleteButton.intrinsicContentSize.width + 12, cancel = cancelButton.intrinsicContentSize.width + 12
        deleteButton.frame = NSRect(x: r.maxX - delete, y: y, width: delete, height: 34)
        cancelButton.frame = NSRect(x: deleteButton.frame.minX - 10 - cancel, y: y, width: cancel, height: 34)
    }
}
