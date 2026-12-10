//
//  AddressViews.swift
//  Aere Browser
//
//  (M12f) The address suggestion card under a focused address field, and the Addresses card (manager + editor).
//  AppKit views with `aere.*` identifiers, drawn in Scribble like the password views.
//
//  Suggestions: `aere.addressSuggestions` (rows `aere.addressSuggestion.<n>`: the name, then "street, city"), the
//  shared `SuggestionsLayer` with `AddressSuggestionKind`. A click or ↓/↑ + Return chooses one (pointer clicks in the
//  card's first 0.5 s are ignored); Esc, a click elsewhere, a blur or a new page dismisses it.
//
//  Addresses card: `aere.addressesCard` in `aere.addressesOverlay`. Rows `aere.addressRow.<n>` with edit
//  (`aere.addressEdit.<n>`) and delete (`aere.addressDelete.<n>`: the first press arms it, the second deletes), Add
//  Address (`aere.addressAddButton`), `aere.addressesEmptyLabel`, `aere.addressesStatus`. The editor
//  (`aere.addressEditor`) has `aere.addressField.<part>` fields (`line1` / `line2` for the street), Save
//  (`aere.addressEditorSave`) and Cancel (`aere.addressEditorCancel`).
//

import AppKit
import Foundation
import SwiftUI
import WebKit

// MARK: - Suggestions under an address field

typealias AddressSuggestionsLayer = SuggestionsLayer<AddressSuggestionKind>
typealias AddressSuggestionsCard = SuggestionsCard<AddressSuggestionKind>

/// The address suggestion card: "Fill address", then one row per address (a pin, the name or organisation /
/// street, and "street, city" under it).
enum AddressSuggestionKind: SuggestionCardKind {
    static let layerIdentifier = "aere.addressSuggestionsLayer"
    static let cardIdentifier = "aere.addressSuggestions"
    static let cardLabel = "Saved addresses"
    static let rowIdentifier = "aere.addressSuggestion"
    static let rowHeight: CGFloat = 40
    static let cardWidths: ClosedRange<CGFloat> = 250...340
    static let maxRows = AddressManager.maxSuggestions
    /// (M12f QA, #174) Another field or another document reusing the card re-arms the click guard.
    static let rearmsWhenRowsChange = true

    static func items(of suggestions: AddressSuggestions) -> [SavedAddress] { suggestions.addresses }
    static func fieldRect(of suggestions: AddressSuggestions) -> CGRect { suggestions.fieldRect }
    static func header(for suggestions: AddressSuggestions) -> String { "Fill address" }

    static func showsSameRows(_ new: AddressSuggestions, as old: AddressSuggestions) -> Bool {
        new.addresses == old.addresses && new.field == old.field && new.isSameFocus(as: old)
    }

    static func row(for address: SavedAddress) -> SuggestionRowContent {
        SuggestionRowContent(title: address.title, detail: address.summary,
                             accessibilityValue: [address.title, address.summary].filter { !$0.isEmpty }.joined(separator: " — "),
                             glyph: .pin, glyphSeed: address.id.uuidString)
    }
}

extension SuggestionRowView where Kind == AddressSuggestionKind {
    var address: SavedAddress { item }
}

// MARK: - Addresses card (manager + editor)

final class AddressesCard: OverlayCardView {
    /// The editor's fields, in order: the street is two fields (`line1`, `line2`), saved as lines of `street`.
    enum EditorField: String, CaseIterable {
        case name, organization, line1, line2, city, region, postalCode, country, phone, email

        var placeholder: String {
            switch self {
            case .name: "Full name"
            case .organization: "Organisation (optional)"
            case .line1: "Street address"
            case .line2: "Apartment, suite, floor (optional)"
            case .city: "City"
            case .region: "State, province or region"
            case .postalCode: "Postal code"
            case .country: "Country"
            case .phone: "Phone"
            case .email: "Email"
            }
        }

        var caption: String {
            switch self {
            case .name: "Name"
            case .organization: "Organisation"
            case .line1: "Street"
            case .line2: "Apartment, suite"
            case .city: "City"
            case .region: "State / region"
            case .postalCode: "Postal code"
            case .country: "Country"
            case .phone: "Phone"
            case .email: "Email"
            }
        }

    }

    private let scrollView = NSScrollView()
    private let list = FlippedView()
    private let emptyLabel = ScribbleLabels.body("", size: 12.5)
    let statusLabel = ScribbleLabels.body("", size: 11.5)
    let addButton: ScribbleNSButton
    private(set) var addresses: [SavedAddress] = []
    private(set) var rows: [AddressRowView] = []
    private(set) var isLoaded = false
    private(set) var armedAddressID: UUID?

    // Editor
    let editorView = FlippedView()
    let editorTitle = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .semibold)
    private(set) var fieldBoxes: [EditorField: ScribbleFieldBox] = [:]
    private var captions: [EditorField: NSTextField] = [:]
    let saveButton: ScribbleNSButton
    let cancelButton: ScribbleNSButton
    /// The address being edited (nil: the list shows). A new address has an id no saved one has.
    private(set) var editing: SavedAddress?
    private(set) var isNewAddress = false
    var isEditing: Bool { editing != nil }

    var onSave: ((SavedAddress) -> SavedAddress?)?
    var onDelete: ((SavedAddress) -> Void)?
    var profileID: UUID

    static let rowHeight: CGFloat = 50
    static let maxListHeight: CGFloat = 360
    private let width: CGFloat = 540

    init(profileID: UUID) {
        self.profileID = profileID
        addButton = ScribbleNSButton.make("Add Address", identifier: "aere.addressAddButton", style: .primary, target: nil,
                                          action: nil)
        saveButton = ScribbleNSButton.make("Save", identifier: "aere.addressEditorSave", style: .primary, target: nil,
                                           action: nil)
        cancelButton = ScribbleNSButton.make("Cancel", identifier: "aere.addressEditorCancel", target: nil, action: nil)
        super.init(identifier: "aere.addressesCard", title: "Addresses")
        for (button, action) in [(addButton, #selector(addClicked)), (saveButton, #selector(saveClicked)),
                                 (cancelButton, #selector(cancelClicked))] {
            button.target = self
            button.action = action
        }
        ScribbleLabels.identify(emptyLabel, "aere.addressesEmptyLabel")
        emptyLabel.setAccessibilityElement(true)
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.maximumNumberOfLines = 2
        emptyLabel.isHidden = true
        ScribbleLabels.identify(statusLabel, "aere.addressesStatus")
        statusLabel.setAccessibilityElement(true)
        statusLabel.lineBreakMode = .byTruncatingTail
        scrollView.documentView = list
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.identifier = NSUserInterfaceItemIdentifier("aere.addressesList")
        scrollView.setAccessibilityIdentifier("aere.addressesList")

        ScribbleLabels.identify(editorView, "aere.addressEditor", label: "Address editor")
        editorView.setAccessibilityElement(true)
        editorView.setAccessibilityRole(.group)
        ScribbleLabels.identify(editorTitle, "aere.addressEditorTitle")
        editorTitle.setAccessibilityElement(true)
        editorView.addSubview(editorTitle)
        for field in EditorField.allCases {
            let box = ScribbleFieldBox(identifier: "aere.addressField.\(field.rawValue)", placeholder: field.placeholder)
            box.field.delegate = self
            let caption = ScribbleLabels.body(field.caption, size: 11, swatch: .inkSecondary, weight: .semibold)
            editorView.addSubview(caption)
            editorView.addSubview(box)
            fieldBoxes[field] = box
            captions[field] = caption
        }
        editorView.isHidden = true
        onSubmit = { [weak self] in
            guard let self, self.isEditing else { return }
            self.saveClicked()
        }
        [scrollView, emptyLabel, addButton, editorView, saveButton, cancelButton, statusLabel].forEach(addSubview)
        saveButton.isHidden = true
        cancelButton.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func field(_ field: EditorField) -> NSTextField { fieldBoxes[field]!.field }

    func show(addresses: [SavedAddress]) {
        self.addresses = addresses
        if let armed = armedAddressID, !addresses.contains(where: { $0.id == armed }) { armedAddressID = nil }
        isLoaded = true
        rebuild()
    }

    func setStatus(_ text: String, isProblem: Bool = false) {
        statusLabel.stringValue = text
        statusLabel.textColor = (isProblem ? AereTheme.Swatch.warningText : AereTheme.Swatch.inkSecondary).nsColor
        statusLabel.setAccessibilityValue(text)
    }

    // MARK: List

    func pressDelete(_ address: SavedAddress) {
        if armedAddressID == address.id {
            armedAddressID = nil
            onDelete?(address)
        } else {
            armedAddressID = address.id
            rebuild()
        }
    }

    private func rebuild() {
        list.subviews.forEach { $0.removeFromSuperview() }
        rows = addresses.enumerated().map { index, address in
            let row = AddressRowView(index: index, address: address, isArmed: address.id == armedAddressID)
            row.onEdit = { [weak self] in self?.beginEditing(address) }
            row.onDelete = { [weak self] in self?.pressDelete(address) }
            list.addSubview(row)
            return row
        }
        emptyLabel.stringValue = "No saved addresses yet. Aere offers to save one when you fill in a form with your address."
        emptyLabel.setAccessibilityValue(emptyLabel.stringValue)
        updateMode()
    }

    // MARK: Editor

    /// Opens the editor for `address` (nil: a new one).
    func beginEditing(_ address: SavedAddress?) {
        armedAddressID = nil
        isNewAddress = address == nil
        let target = address ?? SavedAddress(profileID: profileID)
        editing = target
        editorTitle.stringValue = isNewAddress ? "New address" : "Edit address"
        editorTitle.setAccessibilityValue(editorTitle.stringValue)
        let lines = target.streetLines
        let values: [EditorField: String] = [
            .name: target.name, .organization: target.organization, .line1: lines.first ?? "",
            .line2: lines.dropFirst().joined(separator: ", "), .city: target.city, .region: target.region,
            .postalCode: target.postalCode,
            .country: target.country.isEmpty ? "" : AddressRegions.displayName(forCountry: target.country),
            .phone: target.phone, .email: target.email,
        ]
        for field in EditorField.allCases { self.field(field).stringValue = values[field] ?? "" }
        setStatus("")
        updateMode()
        focus(self.field(.name))
    }

    func cancelEditing() {
        editing = nil
        setStatus("")
        updateMode()
    }

    /// The editor's values as an address (not yet cleaned; the manager cleans on save).
    var editedAddress: SavedAddress? {
        guard var address = editing else { return nil }
        func value(_ field: EditorField) -> String { self.field(field).stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
        address.name = value(.name)
        address.organization = value(.organization)
        address.street = [value(.line1), value(.line2)].filter { !$0.isEmpty }.joined(separator: "\n")
        address.city = value(.city)
        address.region = value(.region)
        address.postalCode = value(.postalCode)
        address.country = value(.country)
        address.phone = value(.phone)
        address.email = value(.email)
        return address
    }

    @objc private func addClicked() { beginEditing(nil) }
    @objc private func cancelClicked() { cancelEditing() }

    @objc func saveClicked() {
        guard let address = editedAddress else { return }
        if address.isEmpty {
            setStatus("Fill in at least one field.", isProblem: true)
            return
        }
        if !address.email.isEmpty, !address.email.contains("@") || address.email.contains(" ") {
            setStatus("That email address doesn't look right.", isProblem: true)
            return
        }
        // (M12f QA, #175) Addresses never hold card data.
        if AddressPolicy.holdsCardNumber(address) {
            setStatus("That looks like a card number. Aere doesn't save cards.", isProblem: true)
            return
        }
        guard let saved = onSave?(address) else {
            setStatus("Couldn't save this address.", isProblem: true)
            return
        }
        editing = nil
        setStatus(isNewAddress ? "Saved \(saved.title)." : "Updated \(saved.title).")
        updateMode()
    }

    private func updateMode() {
        let editingNow = isEditing
        editorView.isHidden = !editingNow
        saveButton.isHidden = !editingNow
        cancelButton.isHidden = !editingNow
        addButton.isHidden = editingNow
        let nothing = addresses.isEmpty
        emptyLabel.isHidden = editingNow || !(nothing && isLoaded)
        scrollView.isHidden = editingNow || nothing
        needsLayout = true
        if let overlay = superview {
            overlay.needsLayout = true
            overlay.layoutSubtreeIfNeeded()
        }
    }

    // MARK: Layout

    private static let fieldHeight: CGFloat = 34
    private static let captionHeight: CGFloat = 15
    private static let editorRowHeight: CGFloat = captionHeight + 2 + fieldHeight + 8

    /// The editor's rows: one wide field, or two side by side.
    private var editorRows: [[EditorField]] {
        [[.name, .organization], [.line1], [.line2], [.city, .region], [.postalCode, .country], [.phone, .email]]
    }

    private var editorHeight: CGFloat { 26 + CGFloat(editorRows.count) * Self.editorRowHeight }

    private var listContentHeight: CGFloat { CGFloat(rows.count) * Self.rowHeight }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        var h = 16 + titleLabel.fittingSize.height + 14
        if isEditing {
            h += editorHeight
        } else {
            h += addresses.isEmpty ? 44 : min(listContentHeight, Self.maxListHeight)
        }
        h += 12 + 34 + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        let buttonsY = r.maxY - 34
        let top = r.minY

        // List mode.
        let addWidth = addButton.intrinsicContentSize.width + 6
        addButton.frame = NSRect(x: r.minX, y: buttonsY, width: addWidth, height: 34)
        emptyLabel.frame = NSRect(x: r.minX, y: top + 4, width: r.width, height: 36)
        scrollView.frame = NSRect(x: r.minX - 6, y: top, width: r.width + 12, height: max(0, buttonsY - 12 - top))
        let rowWidth = scrollView.contentSize.width
        list.frame = NSRect(x: 0, y: 0, width: rowWidth, height: max(listContentHeight, scrollView.contentSize.height))
        var y: CGFloat = 0
        for row in rows {
            row.frame = NSRect(x: 0, y: y, width: rowWidth, height: Self.rowHeight)
            y += Self.rowHeight
        }

        // Editor mode.
        editorView.frame = NSRect(x: r.minX, y: top, width: r.width, height: max(0, buttonsY - 12 - top))
        editorTitle.frame = NSRect(x: 0, y: 0, width: r.width, height: 18)
        var rowY: CGFloat = 26
        let gap: CGFloat = 12
        for fields in editorRows {
            let columnWidth = fields.count == 1 ? r.width : (r.width - gap) / 2
            for (index, field) in fields.enumerated() {
                let x = CGFloat(index) * (columnWidth + gap)
                captions[field]?.frame = NSRect(x: x + 2, y: rowY, width: columnWidth - 4, height: Self.captionHeight)
                fieldBoxes[field]?.frame = NSRect(x: x, y: rowY + Self.captionHeight + 2, width: columnWidth,
                                                  height: Self.fieldHeight)
            }
            rowY += Self.editorRowHeight
        }
        let saveWidth = max(90, saveButton.intrinsicContentSize.width + 6)
        let cancelWidth = max(90, cancelButton.intrinsicContentSize.width + 6)
        saveButton.frame = NSRect(x: r.maxX - saveWidth, y: buttonsY, width: saveWidth, height: 34)
        cancelButton.frame = NSRect(x: saveButton.frame.minX - 10 - cancelWidth, y: buttonsY, width: cancelWidth, height: 34)

        // The status line shares the buttons' row: right of Add Address, or left of Cancel while editing.
        let statusX = isEditing ? r.minX : addButton.frame.maxX + 14
        let statusMaxX = isEditing ? cancelButton.frame.minX - 12 : r.maxX
        statusLabel.frame = NSRect(x: statusX, y: buttonsY + 9, width: max(0, statusMaxX - statusX), height: 16)
    }
}

/// One saved address: the name, "street, city, country" under it, edit and delete.
final class AddressRowView: NSView {
    let address: SavedAddress
    let titleLabel: NSTextField
    let detailLabel: NSTextField
    let editButton: ScribbleIconButton
    let deleteButton: ScribbleIconButton
    let isArmed: Bool
    var onEdit: (() -> Void)?
    var onDelete: (() -> Void)?

    init(index: Int, address: SavedAddress, isArmed: Bool) {
        self.address = address
        self.isArmed = isArmed
        titleLabel = ScribbleLabels.body(address.title, size: 13, swatch: .ink, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        var detail = address.summary
        if !address.country.isEmpty {
            let country = AddressRegions.displayName(forCountry: address.country)
            detail = detail.isEmpty ? country : "\(detail), \(country)"
        }
        detailLabel = ScribbleLabels.body(isArmed ? "Press × again to delete this address" : detail, size: 11.5,
                                          swatch: isArmed ? .accent : .inkSecondary)
        detailLabel.lineBreakMode = .byTruncatingTail
        editButton = ScribbleIconButton(glyph: .pen, identifier: "aere.addressEdit.\(index)", label: "Edit Address")
        deleteButton = ScribbleIconButton(glyph: .close, identifier: "aere.addressDelete.\(index)",
                                          label: isArmed ? "Delete Address (press again)" : "Delete Address")
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.addressRow.\(index)", label: address.title)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityValue(detail)
        deleteButton.setAccessibilityValue(isArmed ? "armed" : "")
        if isArmed { deleteButton.glyphColor = .accent }
        editButton.target = self
        editButton.action = #selector(editClicked)
        deleteButton.target = self
        deleteButton.action = #selector(deleteClicked)
        [titleLabel, detailLabel, editButton, deleteButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    @objc private func editClicked() { onEdit?() }
    @objc private func deleteClicked() { onDelete?() }

    override func layout() {
        super.layout()
        let button: CGFloat = 28
        let y = (bounds.height - button) / 2
        deleteButton.frame = NSRect(x: bounds.width - button - 4, y: y, width: button, height: button)
        editButton.frame = NSRect(x: deleteButton.frame.minX - button - 2, y: y, width: button, height: button)
        let textWidth = max(0, editButton.frame.minX - 8 - 10)
        titleLabel.frame = NSRect(x: 10, y: 7, width: textWidth, height: 18)
        detailLabel.frame = NSRect(x: 10, y: 26, width: textWidth, height: 16)
    }
}
