//
//  PasswordViews.swift
//  Aere Browser
//
//  (M12c) The password suggestion card shown under a focused login field, and the Passwords card (manager).
//  Both are AppKit views with `aere.*` identifiers, drawn in Scribble like the History card. No view ever shows
//  or exposes a password: rows show origins and user names only.
//
//  Suggestions: `aere.passwordSuggestions` (rows `aere.passwordSuggestion.<n>`, user names only), the shared
//  `SuggestionsLayer` (BrowserShell/SuggestionsLayer.swift) with `PasswordSuggestionKind`. A click or ↓/↑ + Return
//  chooses one; Esc, a click elsewhere, a blur or a new page dismisses it.
//
//  Passwords card: `aere.passwordsCard` in `aere.passwordsOverlay`. Search (`aere.passwordsSearchField`), rows
//  `aere.passwordRow.<n>` with copy user name (`aere.passwordCopyUsername.<n>`), copy password
//  (`aere.passwordCopyPassword.<n>`, after "confirm it's you") and delete (`aere.passwordDelete.<n>`: the first
//  press arms it, the second deletes), then the "Never saved" sites (`aere.passwordException.<n>`, remove
//  `aere.passwordExceptionRemove.<n>`). `aere.passwordsEmptyLabel`, `aere.passwordsStatus`.
//

import AppKit
import Foundation
import SwiftUI
import WebKit

// MARK: - Suggestions under a login field

typealias PasswordSuggestionsLayer = SuggestionsLayer<PasswordSuggestionKind>
typealias PasswordSuggestionsCard = SuggestionsCard<PasswordSuggestionKind>
typealias PasswordSuggestionRowView = SuggestionRowView<PasswordSuggestionKind>

/// The password suggestion card: "Saved for <host>", then one row per user name (a key glyph, never the password).
enum PasswordSuggestionKind: SuggestionCardKind {
    static let layerIdentifier = "aere.passwordSuggestionsLayer"
    static let cardIdentifier = "aere.passwordSuggestions"
    static let cardLabel = "Saved passwords"
    static let rowIdentifier = "aere.passwordSuggestion"
    static let rowHeight: CGFloat = 30
    static let cardWidths: ClosedRange<CGFloat> = 220...320
    static let maxRows = 6
    static let rearmsWhenRowsChange = false

    static func items(of suggestions: PasswordSuggestions) -> [SavedLogin] { suggestions.logins }
    static func fieldRect(of suggestions: PasswordSuggestions) -> CGRect { suggestions.fieldRect }

    static func header(for suggestions: PasswordSuggestions) -> String {
        "Saved for \(PasswordPolicy.displayHost(ofOrigin: suggestions.origin))"
    }

    static func showsSameRows(_ new: PasswordSuggestions, as old: PasswordSuggestions) -> Bool { new.logins == old.logins }

    static func row(for login: SavedLogin) -> SuggestionRowContent {
        let name = login.username.isEmpty ? "No user name" : login.username
        return SuggestionRowContent(title: name, titleSwatch: login.username.isEmpty ? .inkSecondary : .ink,
                                    accessibilityValue: name, glyph: .lock, glyphSeed: login.id)
    }
}

extension SuggestionRowView where Kind == PasswordSuggestionKind {
    var login: SavedLogin { item }
}

// MARK: - Passwords card (manager)

final class PasswordsCard: OverlayCardView {
    let searchBox = ScribbleFieldBox(identifier: "aere.passwordsSearchField", placeholder: "Search sites and user names")
    private let scrollView = NSScrollView()
    private let list = FlippedView()
    private let emptyLabel = ScribbleLabels.body("", size: 12.5)
    let statusLabel = ScribbleLabels.body("", size: 11.5)
    private var neverHeader: NSTextField?
    private(set) var logins: [SavedLogin] = []
    private(set) var exceptions: [PasswordExceptionRecord] = []
    /// What the rows show (search applied).
    private(set) var shownLogins: [SavedLogin] = []
    private(set) var shownExceptions: [PasswordExceptionRecord] = []
    private(set) var rows: [PasswordRowView] = []
    private(set) var exceptionRows: [PasswordExceptionRowView] = []
    /// True once the first load arrived (tests wait on it).
    private(set) var isLoaded = false
    /// The login whose delete button is armed (the next press deletes it).
    private(set) var armedLoginID: String?
    /// Until when copying passwords needs no new confirmation ("confirm it's you" lasts 5 minutes, and ends when
    /// the card closes: a reopened card asks again).
    var unlockedUntil: Date?
    var isUnlocked: Bool { unlockedUntil.map { $0 > Date() } ?? false }
    /// A "confirm it's you" is being asked (another copy press waits for it rather than asking twice).
    var isAuthenticating = false
    static let unlockDuration: TimeInterval = 5 * 60

    var onCopyUsername: ((SavedLogin) -> Void)?
    var onCopyPassword: ((SavedLogin) -> Void)?
    var onDelete: ((SavedLogin) -> Void)?
    var onRemoveException: ((PasswordExceptionRecord) -> Void)?

    static let rowHeight: CGFloat = 46
    static let exceptionRowHeight: CGFloat = 34
    static let headerHeight: CGFloat = 30
    static let maxListHeight: CGFloat = 400

    init() {
        super.init(identifier: "aere.passwordsCard", title: "Passwords")
        searchBox.field.delegate = self
        ScribbleLabels.identify(emptyLabel, "aere.passwordsEmptyLabel")
        emptyLabel.setAccessibilityElement(true)
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.maximumNumberOfLines = 2
        emptyLabel.isHidden = true
        ScribbleLabels.identify(statusLabel, "aere.passwordsStatus")
        statusLabel.setAccessibilityElement(true)
        statusLabel.lineBreakMode = .byTruncatingTail
        scrollView.documentView = list
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.identifier = NSUserInterfaceItemIdentifier("aere.passwordsList")
        scrollView.setAccessibilityIdentifier("aere.passwordsList")
        [searchBox, scrollView, emptyLabel, statusLabel].forEach(addSubview)
        focus(searchBox.field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var searchText: String { searchBox.field.stringValue }

    @objc func controlTextDidChange(_ obj: Notification) { rebuild() }

    func show(logins: [SavedLogin], exceptions: [PasswordExceptionRecord]) {
        self.logins = logins
        self.exceptions = exceptions
        if let armed = armedLoginID, !logins.contains(where: { $0.id == armed }) { armedLoginID = nil }
        isLoaded = true
        rebuild()
    }

    func setStatus(_ text: String, isProblem: Bool = false) {
        statusLabel.stringValue = text
        statusLabel.textColor = (isProblem ? AereTheme.Swatch.warningText : AereTheme.Swatch.inkSecondary).nsColor
        statusLabel.setAccessibilityValue(text)
    }

    /// The × of a row: the first press arms it, the second (on the same row) deletes.
    func pressDelete(_ login: SavedLogin) {
        if armedLoginID == login.id {
            armedLoginID = nil
            onDelete?(login)
        } else {
            armedLoginID = login.id
            rebuild()
        }
    }

    private func matches(_ text: String, _ fields: [String]) -> Bool {
        let terms = text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return true }
        let haystack = fields.joined(separator: " ").lowercased()
        return terms.allSatisfy { haystack.contains($0) }
    }

    private func rebuild() {
        list.subviews.forEach { $0.removeFromSuperview() }
        let query = searchText
        shownLogins = logins.filter { matches(query, [$0.origin, $0.host, $0.username]) }
        shownExceptions = exceptions.filter { matches(query, [$0.origin, $0.host]) }
        rows = shownLogins.enumerated().map { index, login in
            let row = PasswordRowView(index: index, login: login, isArmed: login.id == armedLoginID)
            row.onCopyUsername = { [weak self] in self?.onCopyUsername?(login) }
            row.onCopyPassword = { [weak self] in self?.onCopyPassword?(login) }
            row.onDelete = { [weak self] in self?.pressDelete(login) }
            list.addSubview(row)
            return row
        }
        neverHeader = nil
        if !shownExceptions.isEmpty {
            let header = ScribbleLabels.body("Never saved", size: 11.5, swatch: .inkSecondary, weight: .semibold)
            ScribbleLabels.identify(header, "aere.passwordsNeverHeader", label: "Never saved")
            header.setAccessibilityElement(true)
            list.addSubview(header)
            neverHeader = header
        }
        exceptionRows = shownExceptions.enumerated().map { index, record in
            let row = PasswordExceptionRowView(index: index, record: record)
            row.onRemove = { [weak self] in self?.onRemoveException?(record) }
            list.addSubview(row)
            return row
        }
        let nothing = shownLogins.isEmpty && shownExceptions.isEmpty
        if nothing {
            emptyLabel.stringValue = query.trimmingCharacters(in: .whitespaces).isEmpty
                ? "No saved passwords yet. Aere offers to save one when you sign in to a site."
                : "No saved password matches “\(query)”."
            emptyLabel.setAccessibilityValue(emptyLabel.stringValue)
        }
        emptyLabel.isHidden = !(nothing && isLoaded)
        scrollView.isHidden = nothing
        needsLayout = true
        if let overlay = superview {
            overlay.needsLayout = true
            overlay.layoutSubtreeIfNeeded()
        }
    }

    private var listContentHeight: CGFloat {
        CGFloat(rows.count) * Self.rowHeight + (neverHeader == nil ? 0 : Self.headerHeight)
            + CGFloat(exceptionRows.count) * Self.exceptionRowHeight
    }

    private let width: CGFloat = 520

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        var h = 16 + titleLabel.fittingSize.height + 14 + 38 + 12
        h += (shownLogins.isEmpty && shownExceptions.isEmpty) ? 44 : min(listContentHeight, Self.maxListHeight)
        h += 8 + 18 + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        searchBox.frame = NSRect(x: r.minX, y: r.minY, width: r.width, height: 38)
        let top = r.minY + 38 + 12
        let statusY = r.maxY - 18
        statusLabel.frame = NSRect(x: r.minX, y: statusY, width: r.width, height: 16)
        emptyLabel.frame = NSRect(x: r.minX, y: top + 4, width: r.width, height: 36)
        scrollView.frame = NSRect(x: r.minX - 6, y: top, width: r.width + 12, height: max(0, statusY - 8 - top))
        let rowWidth = scrollView.contentSize.width
        list.frame = NSRect(x: 0, y: 0, width: rowWidth, height: max(listContentHeight, scrollView.contentSize.height))
        var y: CGFloat = 0
        for row in rows {
            row.frame = NSRect(x: 0, y: y, width: rowWidth, height: Self.rowHeight)
            y += Self.rowHeight
        }
        if let neverHeader {
            neverHeader.frame = NSRect(x: 6, y: y + 10, width: rowWidth - 12, height: 16)
            y += Self.headerHeight
        }
        for row in exceptionRows {
            row.frame = NSRect(x: 0, y: y, width: rowWidth, height: Self.exceptionRowHeight)
            y += Self.exceptionRowHeight
        }
    }
}

/// One saved login: host and user name, copy user name, copy password, delete. The row's accessibility value is
/// "user name @ origin" (never the password).
final class PasswordRowView: NSView {
    let login: SavedLogin
    let hostLabel: NSTextField
    let detailLabel: NSTextField
    let copyUsernameButton: ScribbleIconButton
    let copyPasswordButton: ScribbleIconButton
    let deleteButton: ScribbleIconButton
    let isArmed: Bool
    var onCopyUsername: (() -> Void)?
    var onCopyPassword: (() -> Void)?
    var onDelete: (() -> Void)?

    init(index: Int, login: SavedLogin, isArmed: Bool) {
        self.login = login
        self.isArmed = isArmed
        hostLabel = ScribbleLabels.body(login.host, size: 13, swatch: .ink, weight: .medium)
        let name = login.username.isEmpty ? "No user name" : login.username
        detailLabel = ScribbleLabels.body(isArmed ? "Press × again to delete this password" : name, size: 11.5,
                                          swatch: isArmed ? .accent : .inkSecondary)
        copyUsernameButton = ScribbleIconButton(glyph: .copy, identifier: "aere.passwordCopyUsername.\(index)",
                                                label: "Copy User Name")
        copyPasswordButton = ScribbleIconButton(glyph: .lock, identifier: "aere.passwordCopyPassword.\(index)",
                                                label: "Copy Password")
        deleteButton = ScribbleIconButton(glyph: .close, identifier: "aere.passwordDelete.\(index)",
                                          label: isArmed ? "Delete Password (press again)" : "Delete Password")
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.passwordRow.\(index)", label: login.host)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityValue("\(login.username) @ \(login.origin)")
        toolTip = login.origin
        copyUsernameButton.isEnabled = !login.username.isEmpty
        deleteButton.setAccessibilityValue(isArmed ? "armed" : "")
        if isArmed { deleteButton.glyphColor = .accent }
        for (button, action) in [(copyUsernameButton, #selector(copyUsernameClicked)),
                                 (copyPasswordButton, #selector(copyPasswordClicked)),
                                 (deleteButton, #selector(deleteClicked))] {
            button.target = self
            button.action = action
        }
        [hostLabel, detailLabel, copyUsernameButton, copyPasswordButton, deleteButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    @objc private func copyUsernameClicked() { onCopyUsername?() }
    @objc private func copyPasswordClicked() { onCopyPassword?() }
    @objc private func deleteClicked() { onDelete?() }

    override func layout() {
        super.layout()
        let button: CGFloat = 28
        let y = (bounds.height - button) / 2
        deleteButton.frame = NSRect(x: bounds.width - button - 4, y: y, width: button, height: button)
        copyPasswordButton.frame = NSRect(x: deleteButton.frame.minX - button - 2, y: y, width: button, height: button)
        copyUsernameButton.frame = NSRect(x: copyPasswordButton.frame.minX - button - 2, y: y, width: button, height: button)
        let textWidth = max(0, copyUsernameButton.frame.minX - 8 - 10)
        hostLabel.frame = NSRect(x: 10, y: 5, width: textWidth, height: 18)
        detailLabel.frame = NSRect(x: 10, y: 24, width: textWidth, height: 16)
    }
}

/// A "never saved" site with a remove button.
final class PasswordExceptionRowView: NSView {
    let record: PasswordExceptionRecord
    let hostLabel: NSTextField
    let removeButton: ScribbleIconButton
    var onRemove: (() -> Void)?

    init(index: Int, record: PasswordExceptionRecord) {
        self.record = record
        hostLabel = ScribbleLabels.body(record.host, size: 13, swatch: .ink)
        removeButton = ScribbleIconButton(glyph: .close, identifier: "aere.passwordExceptionRemove.\(index)",
                                          label: "Remove from Never Saved")
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.passwordException.\(index)", label: record.host)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityValue(record.origin)
        toolTip = record.origin
        removeButton.target = self
        removeButton.action = #selector(removeClicked)
        [hostLabel, removeButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    @objc private func removeClicked() { onRemove?() }

    override func layout() {
        super.layout()
        let button: CGFloat = 28
        removeButton.frame = NSRect(x: bounds.width - button - 4, y: (bounds.height - button) / 2, width: button, height: button)
        hostLabel.frame = NSRect(x: 10, y: (bounds.height - 18) / 2, width: max(0, removeButton.frame.minX - 18), height: 18)
    }
}
