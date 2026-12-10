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
//  (Security round 2026-12-10) "Check Passwords" (`aere.passwordsCheckButton`), "Import…" (`aere.passwordsImportButton`),
//  the summary `aere.passwordsHealthSummary`, a marker per row (`aere.passwordHealth.<n>`, value "compromised,reused,weak"
//  or "") and "Change Password" (`aere.passwordChange.<n>`, flagged rows only). The card wires these itself when it
//  enters a browser window (profile = the window's current Space's), so the shell's `showPasswords()` is unchanged.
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

    static func items(of suggestions: PasswordSuggestions) -> [SavedLogin] {
        (suggestions.offersStrong ? [SavedLogin.strongPasswordRow(origin: suggestions.origin)] : []) + suggestions.logins
    }
    static func fieldRect(of suggestions: PasswordSuggestions) -> CGRect { suggestions.fieldRect }

    static func header(for suggestions: PasswordSuggestions) -> String {
        if suggestions.offersStrong { return "Sign up on \(PasswordPolicy.displayHost(ofOrigin: suggestions.origin))" }
        return "Saved for \(PasswordPolicy.displayHost(ofOrigin: suggestions.origin))"
    }

    static func showsSameRows(_ new: PasswordSuggestions, as old: PasswordSuggestions) -> Bool { new.logins == old.logins && new.offersStrong == old.offersStrong }

    static func row(for login: SavedLogin) -> SuggestionRowContent {
        if login.isStrongPasswordRow {
            return SuggestionRowContent(title: "Use Strong Password", accessibilityValue: "strong", glyph: .lock, glyphSeed: "strong")
        }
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

    // (Security round) Password health and import.
    private(set) var checkButton: ScribbleNSButton!
    private(set) var importButton: ScribbleNSButton!
    let healthSummaryLabel = ScribbleLabels.body("", size: 11.5, swatch: .inkSecondary)
    private(set) var healthReport = PasswordHealthReport()
    /// Health reports applied (tests wait on it).
    private(set) var healthRefreshes = 0
    private(set) var healthProfileID: UUID?
    private weak var healthManager: PasswordManager?
    private weak var browserController: BrowserWindowController?
    private var healthObservers: [NSObjectProtocol] = []
    private var healthGeneration = 0

    static let rowHeight: CGFloat = 46
    static let toolbarHeight: CGFloat = 40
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
        checkButton = .make("Check Passwords", identifier: "aere.passwordsCheckButton", target: self, action: #selector(checkClicked))
        importButton = .make("Import…", identifier: "aere.passwordsImportButton", target: self, action: #selector(importClicked))
        ScribbleLabels.identify(healthSummaryLabel, "aere.passwordsHealthSummary")
        healthSummaryLabel.setAccessibilityElement(true)
        healthSummaryLabel.lineBreakMode = .byWordWrapping
        healthSummaryLabel.maximumNumberOfLines = 2
        [searchBox, checkButton, importButton, healthSummaryLabel, scrollView, emptyLabel, statusLabel].forEach(addSubview)
        focus(searchBox.field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Health and import (Security round)

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else {
            healthObservers.forEach(NotificationCenter.default.removeObserver)
            healthObservers = []
            return
        }
        guard healthProfileID == nil, let controller = window?.windowController as? BrowserWindowController,
              !controller.isIncognito, let manager = AereAppController.shared.passwords else { return }
        browserController = controller
        healthManager = manager
        let profileID = controller.currentSpace.profileID
        healthProfileID = profileID
        let center = NotificationCenter.default
        healthObservers.append(center.addObserver(forName: PasswordManager.healthDidChangeNotification, object: manager,
                                                  queue: .main) { [weak self] note in
            let changed = note.userInfo?["profile"] as? UUID
            MainActor.assumeIsolated {
                guard changed == profileID else { return }
                self?.refreshHealth()
            }
        })
        healthObservers.append(center.addObserver(forName: PasswordManager.didChangeNotification, object: manager,
                                                  queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadLogins() }
        })
        if isLoaded { refreshHealth() }
    }

    /// Lists the profile's logins again (a login was saved, deleted or imported while the card is open).
    func reloadLogins() {
        guard let manager = healthManager, let profileID = healthProfileID else { return }
        Task { @MainActor [weak self] in
            let logins = await manager.logins(profileID: profileID)
            self?.show(logins: logins, exceptions: manager.exceptions(profileID: profileID))
        }
    }

    /// Asks the manager for the markers of the logins shown (local reused / weak, kept compromised marks).
    func refreshHealth() {
        guard let manager = healthManager, let profileID = healthProfileID else { return }
        healthGeneration += 1
        let generation = healthGeneration
        let logins = logins
        Task { @MainActor [weak self] in
            let report = await manager.healthReport(profileID: profileID, logins: logins)
            guard let self, generation == self.healthGeneration else { return }
            self.applyHealth(report)
        }
    }

    func applyHealth(_ report: PasswordHealthReport) {
        healthReport = report
        healthRefreshes += 1
        healthSummaryLabel.stringValue = report.summary
        healthSummaryLabel.setAccessibilityValue(report.summary)
        healthSummaryLabel.textColor = (report.lastError != nil || report.count(.compromised) > 0
            ? AereTheme.Swatch.warningText : AereTheme.Swatch.inkSecondary).nsColor
        checkButton.isEnabled = !report.isChecking
        checkButton.setAccessibilityValue(report.isChecking ? "checking" : "")
        rebuild()
    }

    @objc func checkClicked() {
        guard let manager = healthManager, let profileID = healthProfileID, checkButton.isEnabled else { return }
        checkButton.isEnabled = false
        setStatus("Checking against known data breaches. Only 5 characters of each password's hash leave this Mac.")
        Task { @MainActor [weak self] in
            let ok = await manager.checkPasswords(profileID: profileID)
            guard let self else { return }
            self.checkButton.isEnabled = true
            if ok {
                let n = manager.health.lastCheckedCount
                self.setStatus("Checked \(n) password\(n == 1 ? "" : "s").")
            } else if let error = manager.health.profiles[profileID]?.lastError {
                self.setStatus("Couldn't check for compromised passwords: \(error). Nothing was marked.", isProblem: true)
            } else {
                self.setStatus("") // another check (the weekly one) was already running: its result arrives by itself (#1290)
            }
            self.refreshHealth()
        }
    }

    @objc func importClicked() {
        guard let controller = browserController else { return }
        PasswordImport.perform(in: controller)
    }

    /// "Change Password": the site's change-password page (`/.well-known/change-password`) in a new tab.
    func changePassword(_ login: SavedLogin) {
        guard let controller = browserController, let url = PasswordManager.changePasswordURL(for: login) else { return }
        healthManager?.record("change password \(login.origin)")
        controller.dismissOverlay()
        controller.openTab(url: url)
    }

    var searchText: String { searchBox.field.stringValue }

    @objc func controlTextDidChange(_ obj: Notification) { rebuild() }

    func show(logins: [SavedLogin], exceptions: [PasswordExceptionRecord]) {
        self.logins = logins
        self.exceptions = exceptions
        if let armed = armedLoginID, !logins.contains(where: { $0.id == armed }) { armedLoginID = nil }
        isLoaded = true
        rebuild()
        refreshHealth()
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
            let row = PasswordRowView(index: index, login: login, isArmed: login.id == armedLoginID,
                                      issues: healthReport.issues[login.id] ?? [])
            row.onChangePassword = { [weak self] in self?.changePassword(login) }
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
        var h = 16 + titleLabel.fittingSize.height + 14 + 38 + 12 + Self.toolbarHeight
        h += (shownLogins.isEmpty && shownExceptions.isEmpty) ? 44 : min(listContentHeight, Self.maxListHeight)
        h += 8 + 18 + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        searchBox.frame = NSRect(x: r.minX, y: r.minY, width: r.width, height: 38)
        let toolbarY = r.minY + 38 + 8
        let check = checkButton.intrinsicContentSize, importSize = importButton.intrinsicContentSize
        checkButton.frame = NSRect(x: r.minX, y: toolbarY, width: check.width, height: check.height)
        importButton.frame = NSRect(x: checkButton.frame.maxX + 6, y: toolbarY, width: importSize.width, height: importSize.height)
        let summaryX = importButton.frame.maxX + 10
        healthSummaryLabel.frame = NSRect(x: summaryX, y: toolbarY, width: max(0, r.maxX - summaryX), height: 32)
        let top = r.minY + 38 + 12 + Self.toolbarHeight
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
    /// (Security round) Compromised / reused / weak, and "Change Password" when there is any.
    let issues: [PasswordHealthIssue]
    let healthLabel: PasswordValueLabel
    let changeButton: ScribbleNSButton
    var onCopyUsername: (() -> Void)?
    var onCopyPassword: (() -> Void)?
    var onDelete: (() -> Void)?
    var onChangePassword: (() -> Void)?

    init(index: Int, login: SavedLogin, isArmed: Bool, issues: [PasswordHealthIssue] = []) {
        self.login = login
        self.isArmed = isArmed
        self.issues = issues
        let markers = issues.map(\.title).joined(separator: " · ")
        healthLabel = PasswordValueLabel.make(size: 11, swatch: issues.contains(.compromised) ? .accent : .warningText,
                                              weight: .semibold)
        healthLabel.stringValue = markers
        healthLabel.alignment = .right
        changeButton = .make("Change Password", identifier: "aere.passwordChange.\(index)", target: nil, action: nil)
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
        ScribbleLabels.identify(healthLabel, "aere.passwordHealth.\(index)", label: markers.isEmpty ? "No problems" : markers)
        healthLabel.setAccessibilityElement(true)
        healthLabel.reportedValue = issues.map(\.rawValue).joined(separator: ",")
        healthLabel.isHidden = issues.isEmpty
        changeButton.isHidden = issues.isEmpty
        changeButton.target = self
        changeButton.action = #selector(changeClicked)
        for (button, action) in [(copyUsernameButton, #selector(copyUsernameClicked)),
                                 (copyPasswordButton, #selector(copyPasswordClicked)),
                                 (deleteButton, #selector(deleteClicked))] {
            button.target = self
            button.action = action
        }
        [hostLabel, detailLabel, healthLabel, changeButton, copyUsernameButton, copyPasswordButton, deleteButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    @objc private func copyUsernameClicked() { onCopyUsername?() }
    @objc private func copyPasswordClicked() { onCopyPassword?() }
    @objc private func deleteClicked() { onDelete?() }
    @objc private func changeClicked() { onChangePassword?() }

    override func layout() {
        super.layout()
        let button: CGFloat = 28
        let y = (bounds.height - button) / 2
        deleteButton.frame = NSRect(x: bounds.width - button - 4, y: y, width: button, height: button)
        copyPasswordButton.frame = NSRect(x: deleteButton.frame.minX - button - 2, y: y, width: button, height: button)
        copyUsernameButton.frame = NSRect(x: copyPasswordButton.frame.minX - button - 2, y: y, width: button, height: button)
        var textRight = copyUsernameButton.frame.minX - 8
        if !changeButton.isHidden {
            let size = changeButton.intrinsicContentSize
            changeButton.frame = NSRect(x: textRight - size.width, y: (bounds.height - size.height) / 2, width: size.width,
                                        height: size.height)
            textRight = changeButton.frame.minX - 6
        }
        let textWidth = max(0, textRight - 10)
        hostLabel.frame = NSRect(x: 10, y: 5, width: textWidth, height: 18)
        guard !issues.isEmpty else {
            detailLabel.frame = NSRect(x: 10, y: 24, width: textWidth, height: 16)
            return
        }
        let markerWidth = min(textWidth * 0.6, ceil(healthLabel.attributedStringValue.size().width) + 4)
        healthLabel.frame = NSRect(x: 10 + textWidth - markerWidth, y: 24, width: markerWidth, height: 16)
        detailLabel.frame = NSRect(x: 10, y: 24, width: max(0, textWidth - markerWidth - 6), height: 16)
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
