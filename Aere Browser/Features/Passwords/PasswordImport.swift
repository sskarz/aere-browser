//
//  PasswordImport.swift
//  Aere Browser
//
//  (Security round 2026-12-10) "Import Passwords…": a CSV export from Safari, Chrome, Edge, Brave, Firefox, 1Password or
//  Bitwarden (PasswordCSV.swift) into the current profile's password store.
//
//  Flow: the Passwords card's "Import…" (`aere.passwordsImportButton`) or File ▸ Import ▸ Passwords from CSV File…
//  (`PasswordImport.perform(in:)`) → an Open panel (`openPanelResponder` answers under tests; the test host never shows
//  one) → the file is read once off the main actor (`PasswordImport.read`) and planned against what is saved → the
//  preview card `aere.passwordImportCard`: counts (`aere.passwordImportCounts`, value "new=…,same=…,conflict=…,skipped=…"),
//  skip reasons (`aere.passwordImportSkipped`), a row per conflict (a saved login with a different password:
//  `aere.passwordImportConflict.<n>`, value keep / replace, buttons `aere.passwordImportKeep.<n>` /
//  `aere.passwordImportReplace.<n>`; `aere.passwordImportKeepAll` / `aere.passwordImportReplaceAll`), Import
//  (`aere.passwordImportConfirm`, once) and Cancel. Conflicts are kept unless the user picks Replace. After the import
//  the card offers "Move CSV to Trash" (`aere.passwordImportTrash`, only on a press; `FileManager.trashItem`, a hook under
//  tests) and Done. Refused in incognito. Values are never logged: events hold counts only.
//

import AppKit
import Foundation
import UniformTypeIdentifiers

@MainActor
enum PasswordImport {
    /// Test hook: answers the Open panel (nil = cancelled). Under the XCTest host no panel is ever shown.
    static var openPanelResponder: (() -> URL?)?
    /// Test hook: "moves the file to the Trash" (the real Trash is never touched by tests). Returns false on failure.
    static var trashResponder: ((URL) -> Bool)?
    /// Files handed to the trash (tests).
    private(set) static var trashedFiles: [URL] = []
    /// How many imports incognito windows refused.
    private(set) static var refusedRequests = 0

    static func resetForTests() {
        openPanelResponder = nil
        trashResponder = nil
        trashedFiles = []
        refusedRequests = 0
    }

    /// File ▸ Import ▸ Passwords from CSV File…, the Passwords card's Import…, "Import Passwords" in the Command Bar.
    static func perform(in controller: BrowserWindowController) {
        guard !controller.isIncognito, AereAppController.shared.passwords != nil else {
            refusedRequests += 1
            controller.rootView.pageNotice.show("Passwords can't be imported in a private window.", kind: .problem)
            return
        }
        if let responder = openPanelResponder {
            if let url = responder() { importFile(url, in: controller) }
            return
        }
        guard !controller.isTesting, let window = controller.window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        panel.allowsOtherFileTypes = true
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a passwords export (CSV) from Safari, Chrome, Firefox, Edge, Brave, 1Password or Bitwarden."
        panel.prompt = "Import"
        panel.beginSheetModal(for: window) { [weak controller] response in
            guard response == .OK, let url = panel.url, let controller else { return }
            importFile(url, in: controller)
        }
    }

    /// Reads `url` once off the main actor: a regular file of at most 20 MB, decoded and parsed. Throws PasswordCSVError.
    nonisolated static func read(_ url: URL) async throws -> [PasswordCSV.Entry] {
        try await Task.detached(priority: .userInitiated) {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard let values else { throw PasswordCSVError.unreadable }
            guard values.isRegularFile == true else { throw PasswordCSVError.notAFile }
            if let size = values.fileSize, size > PasswordCSV.maxBytes { throw PasswordCSVError.tooLarge(size) }
            let handle: FileHandle
            do { handle = try FileHandle(forReadingFrom: url) } catch { throw PasswordCSVError.unreadable }
            defer { try? handle.close() }
            // One read, capped: a file that grew after the size check is still refused.
            let data = (try? handle.read(upToCount: PasswordCSV.maxBytes + 1)) ?? nil
            guard let data else { throw PasswordCSVError.empty }
            if data.count > PasswordCSV.maxBytes { throw PasswordCSVError.tooLarge(data.count) }
            return try PasswordCSV.entries(of: data)
        }.value
    }

    /// Reads and plans `url`, then shows the preview card (or a notice saying why not).
    static func importFile(_ url: URL, in controller: BrowserWindowController) {
        guard !controller.isIncognito, let manager = AereAppController.shared.passwords else {
            refusedRequests += 1
            return
        }
        let profileID = controller.currentSpace.profileID
        manager.record("import reading")
        Task { [weak controller, weak manager] in
            let entries: [PasswordCSV.Entry]
            do {
                entries = try await read(url)
            } catch {
                let message = (error as? PasswordCSVError)?.message ?? PasswordCSVError.unreadable.message
                manager?.record("import refused")
                controller?.rootView.pageNotice.show(message, kind: .problem)
                return
            }
            guard let manager, let controller else { return }
            let plan = await manager.importPlan(for: entries, profileID: profileID)
            manager.record("import planned \(plan.countsValue)")
            let card = PasswordImportCard(plan: plan, fileName: url.lastPathComponent)
            card.onImport = { [weak card, weak manager] replacing in
                guard let manager else { return }
                Task { @MainActor in
                    let result = await manager.performImport(plan, replacing: replacing, profileID: profileID)
                    card?.showResult(result)
                }
            }
            card.onTrash = { [weak card] in
                let moved = moveToTrash(url)
                card?.showTrashResult(moved)
            }
            card.onCancel = { [weak controller] in controller?.dismissOverlay() }
            card.onDone = { [weak controller] in controller?.dismissOverlay() }
            controller.presentCard(card, .centered, identifier: "aere.passwordImportOverlay")
        }
    }

    /// Moves the imported file to the Trash (only after the user pressed the button).
    static func moveToTrash(_ url: URL) -> Bool {
        trashedFiles.append(url)
        if let trashResponder { return trashResponder(url) }
        guard !PwnedPasswords.isTestHost else { return false }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            return true
        } catch {
            return false
        }
    }
}

/// What an import did.
nonisolated struct PasswordImportResult: Sendable, Equatable {
    var added = 0
    var replaced = 0
    var kept = 0
    var failed = 0
}

extension PasswordManager {
    /// The plan of `entries` against the profile's saved logins (only the passwords of matching logins are read).
    func importPlan(for entries: [PasswordCSV.Entry], profileID: UUID) async -> PasswordImportPlan {
        let saved = await backend.logins(profileID: profileID)
        // (#1403) Both plans are built off the main actor: a 50,000-row file is a lot of URL parsing.
        let wanted = await Task.detached { Set(PasswordImportPlan.make(entries: entries, saved: [:]).items.map(\.id)) }.value
        var passwords: [String: String] = [:]
        for login in saved where wanted.contains(login.id) {
            passwords[login.id] = await backend.password(profileID: profileID, origin: login.origin, username: login.username)
        }
        return await Task.detached { PasswordImportPlan.make(entries: entries, saved: passwords) }.value
    }

    /// Writes the new logins, and the conflicts in `replacing` (ids), through the profile's store.
    func performImport(_ plan: PasswordImportPlan, replacing: Set<String>, profileID: UUID) async -> PasswordImportResult {
        var result = PasswordImportResult()
        for item in plan.items {
            switch item.status {
            case .same: continue
            case .conflict where !replacing.contains(item.id):
                result.kept += 1
                continue
            case .new, .conflict: break
            }
            // The card may have been open a while: a login saved since the preview is never overwritten by a row that
            // was "new" then (#1289).
            if item.status == .new, let current = await backend.password(profileID: profileID, origin: item.origin, username: item.username) {
                if current != item.password { result.kept += 1 }
                continue
            }
            if await backend.save(profileID: profileID, origin: item.origin, username: item.username, password: item.password) {
                if item.status == .new { result.added += 1 } else { result.replaced += 1 }
            } else {
                result.failed += 1
            }
        }
        record("imported new=\(result.added) replaced=\(result.replaced) kept=\(result.kept) failed=\(result.failed)")
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        return result
    }
}

// MARK: - Preview card

final class PasswordImportCard: OverlayCardView {
    let plan: PasswordImportPlan
    let countsLabel = PasswordValueLabel.make(size: 12.5, swatch: .ink)
    let skippedLabel = ScribbleLabels.body("", size: 12, swatch: .warningText)
    let statusLabel = ScribbleLabels.body("", size: 12, swatch: .inkSecondary)
    private(set) var conflictRows: [PasswordImportConflictRow] = []
    private var moreLabel: NSTextField?
    private(set) var keepAllButton: ScribbleNSButton!
    private(set) var replaceAllButton: ScribbleNSButton!
    private(set) var importButton: ScribbleNSButton!
    private(set) var cancelButton: ScribbleNSButton!
    private(set) var trashButton: ScribbleNSButton!
    private(set) var doneButton: ScribbleNSButton!
    /// Conflict ids the user chose to replace (Keep is the default).
    private(set) var replacing = Set<String>()
    private(set) var result: PasswordImportResult?
    private var importPressed = false
    private var trashPressed = false

    var onImport: ((Set<String>) -> Void)?
    var onTrash: (() -> Void)?
    var onDone: (() -> Void)?

    static let maxConflictRows = 5
    static let conflictRowHeight: CGFloat = 40

    init(plan: PasswordImportPlan, fileName: String) {
        self.plan = plan
        super.init(identifier: "aere.passwordImportCard", title: "Import Passwords")
        let importable = plan.newCount + plan.conflicts.count
        var counts = "\(fileName): \(plan.newCount) new, \(plan.sameCount) already saved"
        if !plan.conflicts.isEmpty { counts += ", \(plan.conflicts.count) different from what's saved" }
        if plan.skippedCount > 0 { counts += ", \(plan.skippedCount) skipped" }
        countsLabel.stringValue = counts + "."
        countsLabel.lineBreakMode = .byTruncatingMiddle
        ScribbleLabels.identify(countsLabel, "aere.passwordImportCounts")
        countsLabel.setAccessibilityElement(true)
        countsLabel.reportedValue = plan.countsValue
        skippedLabel.stringValue = plan.skippedText
        skippedLabel.lineBreakMode = .byWordWrapping
        skippedLabel.maximumNumberOfLines = 2
        ScribbleLabels.identify(skippedLabel, "aere.passwordImportSkipped")
        skippedLabel.setAccessibilityElement(true)
        skippedLabel.setAccessibilityValue(plan.skippedText)
        skippedLabel.isHidden = plan.skippedCount == 0
        ScribbleLabels.identify(statusLabel, "aere.passwordImportStatus")
        statusLabel.setAccessibilityElement(true)
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.maximumNumberOfLines = 2
        statusLabel.stringValue = importable == 0 ? "Nothing new to import." : ""
        statusLabel.setAccessibilityValue(statusLabel.stringValue)

        conflictRows = plan.conflicts.prefix(Self.maxConflictRows).enumerated().map { index, item in
            let row = PasswordImportConflictRow(index: index, item: item)
            row.onChoose = { [weak self] replace in self?.choose(item.id, replace: replace) }
            return row
        }
        if plan.conflicts.count > Self.maxConflictRows {
            let label = ScribbleLabels.body("and \(plan.conflicts.count - Self.maxConflictRows) more (Keep All / Replace All)",
                                            size: 11.5, swatch: .inkSecondary)
            ScribbleLabels.identify(label, "aere.passwordImportMore")
            moreLabel = label
        }
        keepAllButton = .make("Keep All", identifier: "aere.passwordImportKeepAll", target: self, action: #selector(keepAll))
        replaceAllButton = .make("Replace All", identifier: "aere.passwordImportReplaceAll", target: self,
                                 action: #selector(replaceAll))
        importButton = .make(importable == 0 ? "Import" : "Import \(importable)", identifier: "aere.passwordImportConfirm",
                             style: .primary, target: self, action: #selector(importClicked))
        importButton.isEnabled = importable > 0
        cancelButton = .make("Cancel", identifier: "aere.passwordImportCancel", target: self, action: #selector(cancelClicked))
        trashButton = .make("Move CSV to Trash", identifier: "aere.passwordImportTrash", target: self, action: #selector(trashClicked))
        doneButton = .make("Done", identifier: "aere.passwordImportDone", style: .primary, target: self, action: #selector(doneClicked))
        trashButton.isHidden = true
        doneButton.isHidden = true
        keepAllButton.isHidden = plan.conflicts.isEmpty
        replaceAllButton.isHidden = plan.conflicts.isEmpty
        ([countsLabel, skippedLabel, statusLabel, keepAllButton, replaceAllButton, importButton, cancelButton, trashButton,
          doneButton] as [NSView] + conflictRows + (moreLabel.map { [$0] } ?? [])).forEach(addSubview)
        updateChoices()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func choose(_ id: String, replace: Bool) {
        guard result == nil else { return }
        if replace { replacing.insert(id) } else { replacing.remove(id) }
        updateChoices()
    }

    @objc func keepAll() {
        guard result == nil else { return }
        replacing = []
        updateChoices()
    }

    @objc func replaceAll() {
        guard result == nil else { return }
        replacing = Set(plan.conflicts.map(\.id))
        updateChoices()
    }

    private func updateChoices() {
        for row in conflictRows { row.setReplacing(replacing.contains(row.item.id)) }
        keepAllButton.isCircled = !plan.conflicts.isEmpty && replacing.isEmpty
        replaceAllButton.isCircled = !plan.conflicts.isEmpty && replacing.count == plan.conflicts.count
    }

    @objc private func importClicked() {
        guard !importPressed, importButton.isEnabled else { return }
        importPressed = true
        importButton.isEnabled = false
        setStatus("Importing…")
        onImport?(replacing)
    }

    @objc private func cancelClicked() { onCancel?() }
    @objc private func doneClicked() { onDone?() }

    @objc private func trashClicked() {
        guard !trashPressed else { return }
        trashPressed = true
        onTrash?()
    }

    func setStatus(_ text: String, isProblem: Bool = false) {
        statusLabel.stringValue = text
        statusLabel.textColor = (isProblem ? AereTheme.Swatch.warningText : AereTheme.Swatch.inkSecondary).nsColor
        statusLabel.setAccessibilityValue(text)
    }

    func showResult(_ result: PasswordImportResult) {
        self.result = result
        var text = "Imported \(result.added + result.replaced) password\(result.added + result.replaced == 1 ? "" : "s")"
        text += " (\(result.added) new, \(result.replaced) replaced)."
        if result.kept > 0 { text += " Kept \(result.kept) saved password\(result.kept == 1 ? "" : "s")." }
        if result.failed > 0 { text += " \(result.failed) couldn't be saved." }
        text += " You can now move the CSV file to the Trash: it holds your passwords in plain text."
        setStatus(text, isProblem: result.failed > 0)
        importButton.isHidden = true
        cancelButton.isHidden = true
        keepAllButton.isHidden = true
        replaceAllButton.isHidden = true
        conflictRows.forEach { $0.isEnabled = false }
        trashButton.isHidden = false
        doneButton.isHidden = false
        relayout()
    }

    func showTrashResult(_ moved: Bool) {
        trashButton.isEnabled = false
        setStatus(moved ? "Moved the CSV file to the Trash." : "Couldn't move the CSV file to the Trash.", isProblem: !moved)
        trashButton.setAccessibilityValue(moved ? "moved" : "failed")
    }

    private func relayout() {
        needsLayout = true
        if let overlay = superview {
            overlay.needsLayout = true
            overlay.layoutSubtreeIfNeeded()
        }
    }

    private let width: CGFloat = 480

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        var h = 16 + titleLabel.fittingSize.height + 14 + 20
        if !skippedLabel.isHidden { h += 34 }
        if !conflictRows.isEmpty {
            h += 8 + CGFloat(conflictRows.count) * Self.conflictRowHeight + (moreLabel == nil ? 0 : 20) + 40
        }
        h += 8 + 34 + 14 + 36 + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: min(width, maxWidth), height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        var y = r.minY
        countsLabel.frame = NSRect(x: r.minX, y: y, width: r.width, height: 18)
        y += 20
        if !skippedLabel.isHidden {
            skippedLabel.frame = NSRect(x: r.minX, y: y, width: r.width, height: 32)
            y += 34
        }
        if !conflictRows.isEmpty {
            y += 8
            for row in conflictRows {
                row.frame = NSRect(x: r.minX - 6, y: y, width: r.width + 12, height: Self.conflictRowHeight)
                y += Self.conflictRowHeight
            }
            if let moreLabel {
                moreLabel.frame = NSRect(x: r.minX, y: y + 2, width: r.width, height: 16)
                y += 20
            }
            let keep = keepAllButton.intrinsicContentSize, replace = replaceAllButton.intrinsicContentSize
            keepAllButton.frame = NSRect(x: r.minX, y: y + 4, width: keep.width, height: keep.height)
            replaceAllButton.frame = NSRect(x: keepAllButton.frame.maxX + 8, y: y + 4, width: replace.width, height: replace.height)
            y += 40
        }
        y += 8
        statusLabel.frame = NSRect(x: r.minX, y: y, width: r.width, height: 32)
        y += 34 + 14
        var x = r.maxX
        for button in [importButton, cancelButton, doneButton, trashButton].compactMap({ $0 }) where !button.isHidden {
            let size = button.intrinsicContentSize
            x -= size.width
            button.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
            x -= 8
        }
    }
}

/// One conflict: host and user name, Keep / Replace (the chosen one circled). Value "keep" or "replace".
final class PasswordImportConflictRow: NSView {
    let item: PasswordImportItem
    let label: NSTextField
    let keepButton: ScribbleNSButton
    let replaceButton: ScribbleNSButton
    private(set) var isReplacing = false
    var onChoose: ((Bool) -> Void)?
    var isEnabled = true {
        didSet { keepButton.isEnabled = isEnabled; replaceButton.isEnabled = isEnabled }
    }

    init(index: Int, item: PasswordImportItem) {
        self.item = item
        let name = item.username.isEmpty ? "No user name" : item.username
        label = ScribbleLabels.body("\(item.host) · \(name)", size: 12.5, swatch: .ink)
        label.lineBreakMode = .byTruncatingMiddle
        keepButton = .make("Keep", identifier: "aere.passwordImportKeep.\(index)", target: nil, action: nil)
        replaceButton = .make("Replace", identifier: "aere.passwordImportReplace.\(index)", target: nil, action: nil)
        super.init(frame: .zero)
        ScribbleLabels.identify(self, "aere.passwordImportConflict.\(index)", label: "\(item.host) \(name)")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        keepButton.target = self
        keepButton.action = #selector(keepClicked)
        replaceButton.target = self
        replaceButton.action = #selector(replaceClicked)
        [label, keepButton, replaceButton].forEach(addSubview)
        setReplacing(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func setReplacing(_ replacing: Bool) {
        isReplacing = replacing
        keepButton.isCircled = !replacing
        replaceButton.isCircled = replacing
        setAccessibilityValue(replacing ? "replace" : "keep")
    }

    @objc private func keepClicked() { onChoose?(false) }
    @objc private func replaceClicked() { onChoose?(true) }

    override func layout() {
        super.layout()
        let replace = replaceButton.intrinsicContentSize, keep = keepButton.intrinsicContentSize
        let y = (bounds.height - replace.height) / 2
        replaceButton.frame = NSRect(x: bounds.width - replace.width - 6, y: y, width: replace.width, height: replace.height)
        keepButton.frame = NSRect(x: replaceButton.frame.minX - 6 - keep.width, y: y, width: keep.width, height: keep.height)
        label.frame = NSRect(x: 6, y: (bounds.height - 18) / 2, width: max(0, keepButton.frame.minX - 12), height: 18)
    }
}
