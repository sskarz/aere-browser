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
//  (`aere.passwordCopyPassword.<n>`, after "confirm it's you"), edit (`aere.passwordEdit.<n>`, after the same) and delete
//  (`aere.passwordDelete.<n>`: at once, with Undo), then the "Never saved" sites (`aere.passwordException.<n>`, remove
//  `aere.passwordExceptionRemove.<n>`). `aere.passwordsEmptyLabel`, `aere.passwordsStatus`.
//
//  (Managing things) Both kinds of row have the right-click menu and the keys (`KeyedItemView`). Add Password… and Edit… show
//  the editor in place of the list (`aere.passwordEditor`): site, user name, and a password field that never shows the
//  saved password; left empty it stays as it is.
//
//  (Security round 2026-12-10) "Check Passwords" (`aere.passwordsCheckButton`), "Import…" (`aere.passwordsImportButton`),
//  the summary `aere.passwordsHealthSummary`, a marker per row (`aere.passwordHealth.<n>`, value "compromised,reused,weak"
//  or "") and "Change Password" (`aere.passwordChange.<n>`, flagged rows only). The card wires these itself when it
//  enters a browser window (profile = the window's current Space's), so the shell's `showPasswords()` is unchanged.
//

import AppKit
import Foundation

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
    /// Settings ▸ Passwords & Addresses ▸ Sites that never save: the keyboard starts on the first of them.
    var startsAtNeverSaved = false
    private(set) var logins: [SavedLogin] = []
    private(set) var exceptions: [PasswordExceptionRecord] = []
    /// What the rows show (search applied).
    private(set) var shownLogins: [SavedLogin] = []
    private(set) var shownExceptions: [PasswordExceptionRecord] = []
    private(set) var rows: [PasswordRowView] = []
    private(set) var exceptionRows: [PasswordExceptionRowView] = []
    let keyed = KeyedItemList(markIdentifier: "aere.passwords.focusMark")
    /// True once the first load arrived (tests wait on it).
    private(set) var isLoaded = false
    /// Until when copying passwords needs no new confirmation ("confirm it's you" lasts 5 minutes, and ends when
    /// the card closes: a reopened card asks again).
    var unlockedUntil: Date?
    var isUnlocked: Bool { unlockedUntil.map { $0 > Date() } ?? false }
    /// A "confirm it's you" is being asked (another copy press waits for it rather than asking twice).
    var isAuthenticating = false
    static let unlockDuration: TimeInterval = 5 * 60

    /// "Confirm it's you" (Touch ID or the login password) before a password is copied, edited or deleted; it then lasts
    /// `unlockDuration` on this card. False: refused, and the card says `refusal`.
    func confirmUser(to doing: String, reason: String, refusal: String, with manager: PasswordManager) async -> Bool {
        guard !isAuthenticating else { return false }
        if isUnlocked { return true }
        isAuthenticating = true
        setStatus("Confirm it's you to \(doing)…")
        let allowed = await manager.authenticate(reason: reason)
        isAuthenticating = false
        guard allowed else {
            setStatus("Couldn't confirm it's you, so \(refusal).", isProblem: true)
            return false
        }
        unlockedUntil = Date().addingTimeInterval(Self.unlockDuration)
        setStatus("")
        return true
    }

    /// Saves what was typed. A saved login's change needs the confirmation, and the editor may have been open longer than it
    /// lasts.
    func save(site: String, username: String, password: String, editing login: SavedLogin?, profileID: UUID,
              with manager: PasswordManager) async -> Result<SavedLogin, PasswordManager.EditFailure> {
        if let login {
            guard await confirmUser(to: "save your changes", reason: "change the password for \(login.host)", refusal: "nothing was saved", with: manager) else {
                return .failure(.init(problem: .notConfirmed))
            }
        }
        return await manager.save(site: site, username: username, password: password, editing: login, profileID: profileID)
    }

    var onCopyUsername: ((SavedLogin) -> Void)?
    var onCopyPassword: ((SavedLogin) -> Void)?
    var onDelete: ((SavedLogin) -> Void)?
    var onRemoveException: ((PasswordExceptionRecord) -> Void)?
    /// Asks whether it's the user, then calls `beginEditing`.
    var onEdit: ((SavedLogin) -> Void)?
    var onOpenSite: ((_ origin: String) -> Void)?
    /// Saves the editor; answers the login as it is saved now, or what is wrong.
    var onSave: ((_ site: String, _ username: String, _ password: String, _ login: SavedLogin?) async -> Result<SavedLogin, PasswordManager.EditFailure>)?

    // The editor.
    let addButton: ScribbleNSButton
    let editorView = FlippedView()
    let editorTitle = ScribbleLabels.body("", size: 13, swatch: .ink, weight: .semibold)
    let siteBox = ScribbleFieldBox(identifier: "aere.passwordEditor.site", placeholder: "github.com")
    let usernameBox = ScribbleFieldBox(identifier: "aere.passwordEditor.username", placeholder: "User name or email")
    let passwordBox = SecureFieldBox(identifier: "aere.passwordEditor.password", placeholder: "Password")
    private let captions = ["Site", "User name", "Password"].map { ScribbleLabels.body($0, size: 11, swatch: .inkSecondary, weight: .semibold) }
    let saveButton: ScribbleNSButton
    let cancelButton: ScribbleNSButton
    private(set) var isEditing = false
    /// The login being edited (nil while editing: a new one).
    private(set) var editing: SavedLogin?
    private var isSaving = false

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
        addButton = .make("Add Password…", identifier: "aere.passwordAddButton", target: nil, action: nil)
        saveButton = .make("Save", identifier: "aere.passwordEditor.save", style: .primary, target: nil, action: nil)
        cancelButton = .make("Cancel", identifier: "aere.passwordEditor.cancel", target: nil, action: nil)
        super.init(identifier: "aere.passwordsCard", title: "Passwords")
        searchBox.field.delegate = self
        keyed.onEscape = { [weak self] in self?.onCancel?() }
        keyed.onLeaveTop = { [weak self] in self?.window?.makeFirstResponder(self?.searchBox.field) }
        for (button, action) in [(addButton, #selector(addClicked)), (saveButton, #selector(saveClicked)), (cancelButton, #selector(cancelClicked))] {
            button.target = self
            button.action = action
        }
        ScribbleLabels.identify(editorView, "aere.passwordEditor", label: "Password editor")
        editorView.setAccessibilityElement(true)
        editorView.setAccessibilityRole(.group)
        ScribbleLabels.identify(editorTitle, "aere.passwordEditor.title")
        editorTitle.setAccessibilityElement(true)
        [siteBox.field, usernameBox.field, passwordBox.field].forEach { $0.delegate = self }
        ([editorTitle, siteBox, usernameBox, passwordBox] + captions).forEach(editorView.addSubview)
        [editorView, saveButton, cancelButton].forEach { $0.isHidden = true }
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
        [searchBox, checkButton, importButton, healthSummaryLabel, scrollView, emptyLabel, addButton, editorView, saveButton,
         cancelButton, statusLabel].forEach(addSubview)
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

    @objc func controlTextDidChange(_ obj: Notification) {
        if obj.object as? NSTextField === searchBox.field { rebuild() }
    }

    /// Esc in the editor goes back to the list, as Cancel does: what the editor said goes with it.
    override func leaveForm() -> Bool {
        guard isEditing else { return false }
        cancelClicked()
        return true
    }

    /// ↓ in the search field goes to the first row; Return in the editor saves.
    override func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)) where control === searchBox.field:
            return keyed.focusFirst()
        case #selector(NSResponder.insertNewline(_:)) where isEditing:
            saveClicked()
            return true
        default:
            return super.control(control, textView: textView, doCommandBy: commandSelector)
        }
    }

    // MARK: Editor

    /// Shows the editor for `login` (nil: a new one). The saved password is never read for it, let alone shown.
    func beginEditing(_ login: SavedLogin?) {
        guard window != nil, !isSaving else { return }
        isEditing = true
        editing = login
        editorTitle.stringValue = login.map { "Edit the password for \($0.host)" } ?? "Add a password"
        siteBox.field.stringValue = login.map(Self.siteText) ?? ""
        usernameBox.field.stringValue = login?.username ?? ""
        passwordBox.field.stringValue = ""
        passwordBox.field.placeholderString = login == nil ? "Password" : "Leave empty to keep the saved one"
        setStatus("")
        updateMode()
        focus(login == nil ? siteBox.field : usernameBox.field)
    }

    /// "github.com"; "http://localhost:3000".
    private static func siteText(_ login: SavedLogin) -> String {
        login.origin.hasPrefix("https://") ? String(login.origin.dropFirst(8)) : login.origin
    }

    private func endEditing(focusing id: String? = nil) {
        let id = id ?? editing?.id
        isEditing = false
        editing = nil
        // What was typed goes with the editor.
        [siteBox.field, usernameBox.field].forEach { $0.stringValue = "" }
        passwordBox.field.stringValue = ""
        updateMode()
        if id.map(keyed.focus) != true { focus(searchBox.field) }
    }

    @objc private func addClicked() { beginEditing(nil) }
    @objc private func cancelClicked() {
        setStatus("")
        endEditing()
    }

    @objc private func saveClicked() {
        guard isEditing, !isSaving, let onSave else { return }
        isSaving = true
        saveButton.isEnabled = false
        let login = editing, site = siteBox.field.stringValue, username = usernameBox.field.stringValue
        let password = passwordBox.field.stringValue
        Task { @MainActor [weak self] in
            let result = await onSave(site, username, password, login)
            guard let self else { return }
            self.isSaving = false
            self.saveButton.isEnabled = true
            switch result {
            case .failure(let failure): self.setStatus(failure.problem.message, isProblem: true)
            case .success(let saved):
                // (The list is read again a moment later: its row has another id when the site or the user name changed.)
                if !self.logins.contains(where: { $0.id == saved.id }) {
                    self.logins = self.logins.filter { $0.id != login?.id } + [saved]
                    self.rebuild()
                }
                self.endEditing(focusing: saved.id)
                self.setStatus(login == nil ? "Saved the password." : "Saved your changes.")
            }
        }
    }

    private func updateMode() {
        [editorView, saveButton, cancelButton].forEach { $0.isHidden = !isEditing }
        [searchBox, checkButton, importButton, healthSummaryLabel, addButton].forEach { $0.isHidden = isEditing }
        let nothing = shownLogins.isEmpty && shownExceptions.isEmpty
        emptyLabel.isHidden = isEditing || !(nothing && isLoaded)
        scrollView.isHidden = isEditing || nothing
        needsLayout = true
        if let overlay = superview {
            overlay.needsLayout = true
            overlay.layoutSubtreeIfNeeded()
        }
    }

    func show(logins: [SavedLogin], exceptions: [PasswordExceptionRecord]) {
        self.logins = logins
        self.exceptions = exceptions
        isLoaded = true
        rebuild()
        if startsAtNeverSaved {
            startsAtNeverSaved = false
            layoutSubtreeIfNeeded()
            exceptionRows.first.map { _ = keyed.focus($0.itemID) }
        }
        refreshHealth()
    }

    func setStatus(_ text: String, isProblem: Bool = false) {
        statusLabel.stringValue = text
        statusLabel.textColor = (isProblem ? AereTheme.Swatch.warningText : AereTheme.Swatch.inkSecondary).nsColor
        statusLabel.setAccessibilityValue(text)
    }

    /// Only for a password the Keychain won't give up, so there would be no Undo: asks, then deletes the login if it is still
    /// saved.
    func askToDelete(_ login: SavedLogin, delete: @escaping () -> Void) {
        let anchor = rows.first { $0.login.id == login.id }?.deleteButton
        let what = login.username.isEmpty ? "the password for \(login.host)" : "the password for \(login.username) on \(login.host)"
        ItemDeleteConfirm.ask("Delete \(what)? It goes from your Mac's Keychain. Your account on the site stays.",
                              identifier: "aere.passwordDeleteAsk", at: anchor ?? self) { [weak self] in
            guard let self, self.logins.contains(where: { $0.id == login.id }) else { return }
            delete()
        }
    }

    private func matches(_ text: String, _ fields: [String]) -> Bool {
        let terms = text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return true }
        let haystack = fields.joined(separator: " ").lowercased()
        return terms.allSatisfy { haystack.contains($0) }
    }

    private func rebuild() {
        keyed.update {
            makeRows()
            return rows + exceptionRows
        }
        updateMode()
    }

    private func makeRows() {
        list.subviews.forEach { $0.removeFromSuperview() }
        let query = searchText
        shownLogins = logins.filter { matches(query, [$0.origin, $0.host, $0.username]) }
        shownExceptions = exceptions.filter { matches(query, [$0.origin, $0.host]) }
        rows = shownLogins.enumerated().map { index, login in
            let row = PasswordRowView(index: index, login: login, issues: healthReport.issues[login.id] ?? [])
            row.onChangePassword = { [weak self] in self?.changePassword(login) }
            row.onCopyUsername = { [weak self] in self?.onCopyUsername?(login) }
            row.onCopyPassword = { [weak self] in self?.onCopyPassword?(login) }
            row.onOpen = { [weak self] in self?.onEdit?(login) }
            row.onDelete = { [weak self] in self?.onDelete?(login) }
            row.itemMenu = { [weak self] in self?.menu(for: login) ?? ItemMenu() }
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
            row.onDelete = { [weak self] in self?.onRemoveException?(record) }
            row.itemMenu = { [weak self] in
                ItemMenu(open: [.init("Open Site", "aere.menu.password.openSite") { self?.onOpenSite?(record.origin) }],
                         delete: [.init("Remove from Never Saved", "aere.menu.password.removeException") { self?.onRemoveException?(record) }])
            }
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
    }

    private func menu(for login: SavedLogin) -> ItemMenu {
        var own: [ItemMenu.Entry] = [
            .action(.init("Edit…", "aere.menu.password.edit") { [weak self] in self?.onEdit?(login) }),
            .action(.init("Copy User Name", "aere.menu.password.copyUsername", isEnabled: !login.username.isEmpty) { [weak self] in self?.onCopyUsername?(login) }),
            .action(.init("Copy Password", "aere.menu.password.copyPassword") { [weak self] in self?.onCopyPassword?(login) }),
        ]
        if healthReport.issues[login.id] != nil {
            own.append(.action(.init("Change Password on the Site", "aere.menu.password.change") { [weak self] in self?.changePassword(login) }))
        }
        return ItemMenu(open: [.init("Open Site", "aere.menu.password.openSite") { [weak self] in self?.onOpenSite?(login.origin) }], own: own,
                        delete: [.init("Delete Password", "aere.menu.password.delete") { [weak self] in self?.onDelete?(login) }])
    }

    private var listContentHeight: CGFloat {
        CGFloat(rows.count) * Self.rowHeight + (neverHeader == nil ? 0 : Self.headerHeight)
            + CGFloat(exceptionRows.count) * Self.exceptionRowHeight
    }

    private let width: CGFloat = 520
    private static let editorFieldStep: CGFloat = 60
    private static let editorHeight: CGFloat = 26 + 3 * editorFieldStep

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        var h = 16 + titleLabel.fittingSize.height + 14
        if isEditing {
            h += Self.editorHeight + 24
        } else {
            h += 38 + 12 + Self.toolbarHeight
            h += (shownLogins.isEmpty && shownExceptions.isEmpty) ? 44 : min(listContentHeight, Self.maxListHeight)
        }
        h += 10 + 34 + Self.padding + AereTheme.shadowOffset + 2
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
        let buttonsY = r.maxY - 34
        let addWidth = addButton.intrinsicContentSize.width, saveWidth = max(90, saveButton.intrinsicContentSize.width + 6)
        let cancelWidth = max(90, cancelButton.intrinsicContentSize.width + 6)
        addButton.frame = NSRect(x: r.minX, y: buttonsY, width: addWidth, height: 34)
        saveButton.frame = NSRect(x: r.maxX - saveWidth, y: buttonsY, width: saveWidth, height: 34)
        cancelButton.frame = NSRect(x: saveButton.frame.minX - 10 - cancelWidth, y: buttonsY, width: cancelWidth, height: 34)
        // What is wrong gets a whole line in the editor; the list's status shares the buttons' row.
        statusLabel.frame = isEditing ? NSRect(x: r.minX, y: buttonsY - 26, width: r.width, height: 16)
            : NSRect(x: addButton.frame.maxX + 12, y: buttonsY + 9, width: max(0, r.maxX - addButton.frame.maxX - 12), height: 16)
        editorView.frame = NSRect(x: r.minX, y: r.minY, width: r.width, height: Self.editorHeight)
        editorTitle.frame = NSRect(x: 0, y: 0, width: r.width, height: 18)
        for (index, box) in [siteBox, usernameBox, passwordBox].enumerated() {
            let y = 26 + CGFloat(index) * Self.editorFieldStep
            captions[index].frame = NSRect(x: 2, y: y, width: r.width - 4, height: 15)
            box.frame = NSRect(x: 0, y: y + 17, width: r.width, height: 34)
        }
        emptyLabel.frame = NSRect(x: r.minX, y: top + 4, width: r.width, height: 36)
        scrollView.frame = NSRect(x: r.minX - 6, y: top, width: r.width + 12, height: max(0, buttonsY - 10 - top))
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
final class PasswordRowView: KeyedItemView {
    let login: SavedLogin
    let hostLabel: NSTextField
    let detailLabel: NSTextField
    let copyUsernameButton: ScribbleIconButton
    let copyPasswordButton: ScribbleIconButton
    let editButton: ScribbleIconButton
    let deleteButton: ScribbleIconButton
    /// (Security round) Compromised / reused / weak, and "Change Password" when there is any.
    let issues: [PasswordHealthIssue]
    let healthLabel: PasswordValueLabel
    let changeButton: ScribbleNSButton
    var onCopyUsername: (() -> Void)?
    var onCopyPassword: (() -> Void)?
    var onChangePassword: (() -> Void)?

    init(index: Int, login: SavedLogin, issues: [PasswordHealthIssue] = []) {
        self.login = login
        self.issues = issues
        let markers = issues.map(\.title).joined(separator: " · ")
        healthLabel = PasswordValueLabel.make(size: 11, swatch: issues.contains(.compromised) ? .accent : .warningText,
                                              weight: .semibold)
        healthLabel.stringValue = markers
        healthLabel.alignment = .right
        changeButton = .make("Change Password", identifier: "aere.passwordChange.\(index)", target: nil, action: nil)
        hostLabel = ScribbleLabels.body(login.host, size: 13, swatch: .ink, weight: .medium)
        let name = login.username.isEmpty ? "No user name" : login.username
        detailLabel = ScribbleLabels.body(name, size: 11.5, swatch: .inkSecondary)
        copyUsernameButton = ScribbleIconButton(glyph: .copy, identifier: "aere.passwordCopyUsername.\(index)",
                                                label: "Copy User Name")
        copyPasswordButton = ScribbleIconButton(glyph: .lock, identifier: "aere.passwordCopyPassword.\(index)",
                                                label: "Copy Password")
        editButton = ScribbleIconButton(glyph: .pen, identifier: "aere.passwordEdit.\(index)", label: "Edit Password…")
        deleteButton = ScribbleIconButton(glyph: .close, identifier: "aere.passwordDelete.\(index)", label: "Delete Password")
        super.init(itemID: login.id, kind: "password")
        ScribbleLabels.identify(self, "aere.passwordRow.\(index)", label: login.host)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityValue("\(login.username) @ \(login.origin)")
        toolTip = login.origin
        copyUsernameButton.isEnabled = !login.username.isEmpty
        ScribbleLabels.identify(healthLabel, "aere.passwordHealth.\(index)", label: markers.isEmpty ? "No problems" : markers)
        healthLabel.setAccessibilityElement(true)
        healthLabel.reportedValue = issues.map(\.rawValue).joined(separator: ",")
        healthLabel.isHidden = issues.isEmpty
        changeButton.isHidden = issues.isEmpty
        changeButton.target = self
        changeButton.action = #selector(changeClicked)
        for (button, action) in [(copyUsernameButton, #selector(copyUsernameClicked)),
                                 (copyPasswordButton, #selector(copyPasswordClicked)),
                                 (editButton, #selector(editClicked)), (deleteButton, #selector(deleteClicked))] {
            button.target = self
            button.action = action
        }
        deleteButton.removesAtOnce = true
        [hostLabel, detailLabel, healthLabel, changeButton, copyUsernameButton, copyPasswordButton, editButton, deleteButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func editClicked() { onOpen?() }
    @objc private func copyUsernameClicked() { onCopyUsername?() }
    @objc private func copyPasswordClicked() { onCopyPassword?() }
    @objc private func deleteClicked() { onDelete?() }
    @objc private func changeClicked() { onChangePassword?() }

    override func layout() {
        super.layout()
        let button: CGFloat = 28
        let y = (bounds.height - button) / 2
        deleteButton.frame = NSRect(x: bounds.width - button - 4, y: y, width: button, height: button)
        editButton.frame = NSRect(x: deleteButton.frame.minX - button - 2, y: y, width: button, height: button)
        copyPasswordButton.frame = NSRect(x: editButton.frame.minX - button - 2, y: y, width: button, height: button)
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
final class PasswordExceptionRowView: KeyedItemView {
    let record: PasswordExceptionRecord
    let hostLabel: NSTextField
    let removeButton: ScribbleIconButton

    init(index: Int, record: PasswordExceptionRecord) {
        self.record = record
        hostLabel = ScribbleLabels.body(record.host, size: 13, swatch: .ink)
        removeButton = ScribbleIconButton(glyph: .close, identifier: "aere.passwordExceptionRemove.\(index)",
                                          label: "Remove from Never Saved")
        super.init(itemID: record.origin, kind: "never")
        ScribbleLabels.identify(self, "aere.passwordException.\(index)", label: record.host)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityValue(record.origin)
        toolTip = record.origin
        removeButton.target = self
        removeButton.action = #selector(removeClicked)
        removeButton.removesAtOnce = true
        [hostLabel, removeButton].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func removeClicked() { onDelete?() }

    override func layout() {
        super.layout()
        let button: CGFloat = 28
        removeButton.frame = NSRect(x: bounds.width - button - 4, y: (bounds.height - button) / 2, width: button, height: button)
        hostLabel.frame = NSRect(x: 10, y: (bounds.height - 18) / 2, width: max(0, removeButton.frame.minX - 18), height: 18)
    }
}
