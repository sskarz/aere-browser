//
//  ProjectToolViews.swift
//  Aere Browser
//
//  (Project tools, 2026-12-22) "Tools and skills" in a project's settings: a row per tool of the project (`ProjectToolRowView`), and
//  the card that adds or changes one (`ProjectToolCard`). The card tries the tool before it is added, as an agent would
//  start it, and says what it found. A key is typed into a field that shows dots, goes to the Keychain, and is never shown
//  again: changing a tool offers to replace it, not to read it.
//

import AereAgentKit
import AppKit
import Foundation
import SwiftUI

extension ProjectContextView {
    /// A row of the Tools section.
    struct ToolItem: Equatable {
        var id: UUID
        var name: String
        /// "14 tools · this project only", "Off · chats don't load it", "Couldn't start: …"
        var line: String
        /// "Runs npx · key in your Keychain", "example.com"
        var detail: String
        var isOn = true
        var hasProblem = false
        var isWeb = false
        /// The agents it can go back to (empty: it was made here).
        var origin: [AgentPaneAgentKind] = []
        var signIn = SignInLook.none

        @MainActor
        init(_ tool: ProjectTool) {
            id = tool.id
            name = tool.name
            isOn = tool.isOn
            isWeb = tool.isWeb
            origin = tool.origin?.agents ?? []
            signIn = SignInLook([tool])
            hasProblem = tool.isOn && tool.problem != nil && signIn != .waiting || signIn == .wanted || signIn == .wantsMore || tool.missingKeys != nil
            if let missing = tool.missingKeys {
                line = "Type its \(missing.count == 1 ? "key" : "keys") again: \(missing.joined(separator: ", "))"
            } else if !tool.isOn {
                line = "Off · chats don’t load it"
            } else if signIn == .waiting {
                line = "Waiting for you to sign in…"
            } else if signIn == .wantsMore {
                line = tool.signIn?.wantsMore == true ? "Sign in again to allow what it needs" : "Sign in again to use it"
            } else if signIn == .wanted {
                line = tool.problem == nil && tool.toolCount != nil ? "Sign in to use all of it" : "Sign in to use it"
            } else if let problem = tool.problem {
                line = "Couldn’t start: \(problem)"
            } else if let count = tool.toolCount {
                line = "\(count) \(count == 1 ? "tool" : "tools") · this project only"
            } else {
                line = "This project only"
            }
            let place: String
            if tool.isWeb {
                place = URL(string: tool.target)?.host() ?? "A web address"
            } else {
                place = "Runs " + ((ProjectToolDraft.words(tool.target)?.first ?? "a program") as NSString).lastPathComponent
            }
            let keys = tool.keyNames.count
            detail = (keys == 0 ? place : "\(place) · \(keys == 1 ? "key" : "\(keys) keys") in your Keychain") + (tool.signIn?.isDone == true ? " · signed in" : "")
        }
    }
}

final class ProjectToolRowView: ProjectKitItemView {
    private(set) var item: ProjectContextView.ToolItem
    var onCheck: (() -> Void)?
    var onMoveBack: (() -> Void)?
    var onSignOut: (() -> Void)?

    init(item: ProjectContextView.ToolItem, identifier: String) {
        self.item = item
        super.init(itemID: item.id.uuidString, kind: "tool", identifier: identifier, optionsLabel: "Tool options")
        apply(item)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(_ item: ProjectContextView.ToolItem) {
        self.item = item
        show(.init(name: item.name, line: item.line, detail: item.detail, isOn: item.isOn, hasProblem: item.hasProblem, picture: .glyph(.plug),
                   action: item.signIn.action))
    }

    override func rowMenu() -> ItemMenu {
        var menu = ItemMenu()
        menu.delete = [.init("Remove from Project", "\(baseID).remove") { [weak self] in self?.onDelete?() }]
        guard !isReadOnly else { return menu }
        menu.open = [.init("Edit…", "\(baseID).edit") { [weak self] in self?.onOpen?() }]
        let isOn = item.isOn
        menu.own = [.action(.init("Check Again", "\(baseID).check", isEnabled: isOn) { [weak self] in self?.onCheck?() }),
                    .action(.init(isOn ? "Turn Off" : "Turn On", "\(baseID).switch") { [weak self] in self?.onSwitch?(!isOn) })]
        menu.own.insert(contentsOf: signInItems(item.signIn, onSignOut: { [weak self] in self?.onSignOut?() }), at: 1)
        if !item.origin.isEmpty {
            menu.own.append(.action(.init("Move Back to \(ProjectSharedTools.names(item.origin))", "\(baseID).moveBack") { [weak self] in self?.onMoveBack?() }))
        }
        return menu
    }
}

// MARK: - The card

/// "Add a tool" / "Edit tool": name, command or address, keys, and what a try found.
final class ProjectToolCard: OverlayCardView {
    /// One key: its name, its value (dots), and × to take it out.
    final class KeyLine {
        let nameBox: ScribbleFieldBox
        let valueBox: ScribbleFieldBox
        let removeButton: ScribbleIconButton
        /// Its value is in the Keychain; it is kept while nothing is typed and the name stays.
        let savedName: String?

        init(index: Int, savedName: String?) {
            self.savedName = savedName
            nameBox = ScribbleFieldBox(identifier: "aere.toolCard.key.\(index).name", placeholder: "Key name")
            valueBox = ScribbleFieldBox(identifier: "aere.toolCard.key.\(index).value",
                                        placeholder: savedName == nil ? "Paste the key" : "Saved. Paste to replace it", isSecret: true)
            removeButton = ScribbleIconButton(glyph: .close, identifier: "aere.toolCard.key.\(index).remove", label: "Remove this key")
            removeButton.lineWidth = 1.3
            nameBox.field.stringValue = savedName ?? ""
        }

        var draft: ProjectToolDraft.Key {
            let name = nameBox.field.stringValue, value = valueBox.field.stringValue
            return .init(name: name, value: value.isEmpty && savedName != nil && savedName == name.trimmingCharacters(in: .whitespacesAndNewlines) ? nil : value)
        }

        var views: [NSView] { [nameBox, valueBox, removeButton] }
    }

    enum Status: Equatable {
        case idle
        case checking
        case works([String])
        case failed(String)
        /// It is there, and wants the person to sign in: that comes when it is in the project.
        case signIn(String, ProjectToolSignInChallenge)
        /// Something in the card is wrong or missing.
        case problem(String)

        /// The accessibility value (tests).
        var value: String {
            switch self {
            case .idle: "idle"
            case .checking: "checking"
            case .works: "works"
            case .failed: "failed"
            case .signIn: "signIn"
            case .problem: "problem"
            }
        }

        var wantsSignIn: Bool { if case .signIn = self { true } else { false } }
    }

    let nameBox = ScribbleFieldBox(identifier: "aere.toolCard.name", placeholder: "Name, like Discord")
    let targetBox = ScribbleFieldBox(identifier: "aere.toolCard.target", placeholder: "Command or web address")
    private let targetHint = ScribbleLabels.body("Like npx -y some-mcp-server", size: 11.5)
    let addKeyButton = ProjectTextLinkButton(title: "+ Add a key", identifier: "aere.toolCard.addKey")
    private let keyHint = ScribbleLabels.body("Kept in your Keychain.", size: 11.5)
    let statusLabel = ScribbleLabels.body("", size: 12, swatch: .ink)
    private(set) var saveButton: ScribbleNSButton!
    private(set) var checkButton: ScribbleNSButton!
    private(set) var cancelButton: ScribbleNSButton!
    private(set) var keyRows: [KeyLine] = []
    private(set) var status = Status.idle
    /// What the last check looked at: the same again needs no second one.
    private var checked: ProjectToolDraft?
    private var nextKeyIndex = 0
    private var isBusy = false
    private var task: Task<Void, Never>?
    let isEdit: Bool

    /// What is wrong with the draft (nil: nothing).
    var problem: ((ProjectToolDraft) -> String?)?
    /// Tries it.
    var check: ((ProjectToolDraft) async -> ProjectToolStarter.Checked)?
    /// Saves it, with what the check found; why it couldn't (nil: saved).
    var save: ((ProjectToolDraft, ProjectToolStarter.Checked) async -> String?)?
    var onSaved: (() -> Void)?

    init(editing tool: ProjectTool? = nil) {
        isEdit = tool != nil
        super.init(identifier: "aere.toolCard", title: tool == nil ? "Add a tool" : "Edit tool")
        keepsTabInside = true
        nameBox.field.stringValue = tool?.name ?? ""
        targetBox.field.stringValue = tool?.target ?? ""
        nameBox.field.delegate = self
        targetBox.field.delegate = self
        for label in [targetHint, keyHint, statusLabel] {
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = 4
            label.cell?.wraps = true
        }
        ScribbleLabels.identify(statusLabel, "aere.toolCard.status")
        statusLabel.setAccessibilityElement(true)
        saveButton = .make(tool == nil ? "Add to Project" : "Save", identifier: "aere.toolCard.save", style: .primary, target: self, action: #selector(saveClicked))
        checkButton = .make("Check", identifier: "aere.toolCard.check", target: self, action: #selector(checkClicked))
        cancelButton = .make("Cancel", identifier: "aere.toolCard.cancel", target: self, action: #selector(cancelClicked))
        addKeyButton.onPress = { [weak self] in
            guard let self, !self.isBusy, let row = self.addKeyRow(savedName: nil) else { return }
            self.edited()
            self.focus(row.nameBox.field)
        }
        onSubmit = { [weak self] in self?.saveClicked() }
        [nameBox, targetBox, targetHint, addKeyButton, keyHint, statusLabel, saveButton, checkButton, cancelButton].forEach(addSubview)
        tool?.keyNames.forEach { addKeyRow(savedName: $0) }
        let missing = (tool?.missingKeys ?? []).compactMap { name in
            let row = addKeyRow(savedName: nil)
            row?.nameBox.field.stringValue = name
            return row
        }
        show(.idle)
        focus(missing.first?.valueBox.field ?? nameBox.field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @discardableResult
    func addKeyRow(savedName: String?) -> KeyLine? {
        guard keyRows.count < ProjectToolDraft.maxKeys else { return nil }
        let row = KeyLine(index: nextKeyIndex, savedName: savedName)
        nextKeyIndex += 1
        row.nameBox.field.delegate = self
        row.valueBox.field.delegate = self
        row.removeButton.target = self
        row.removeButton.action = #selector(removeKeyClicked(_:))
        // (Before the button under them, so Tab goes through the card from top to bottom.)
        row.views.forEach { addSubview($0, positioned: .below, relativeTo: addKeyButton) }
        keyRows.append(row)
        resized()
        return row
    }

    @objc private func removeKeyClicked(_ sender: ScribbleIconButton) {
        guard let index = keyRows.firstIndex(where: { $0.removeButton === sender }) else { return }
        keyRows.remove(at: index).views.forEach { $0.removeFromSuperview() }
        edited()
        resized()
        focus(targetBox.field)
    }

    private func resized() {
        addKeyButton.isHidden = keyRows.count >= ProjectToolDraft.maxKeys
        superview?.needsLayout = true
        needsLayout = true
    }

    var draft: ProjectToolDraft {
        .init(name: nameBox.field.stringValue, target: targetBox.field.stringValue, keys: keyRows.map(\.draft))
    }

    func controlTextDidChange(_ obj: Notification) { edited() }

    /// What a check said no longer counts.
    private func edited() {
        guard status != .idle, status != .checking else { return }
        if case .problem = status { return show(.idle) }
        if !isChecked(draft) { show(.idle) }
    }

    /// The last check was of this very tool. (Another name for it needs no second try.)
    private func isChecked(_ draft: ProjectToolDraft) -> Bool {
        checked.map { $0.target == draft.target && $0.keys == draft.keys } ?? false
    }

    func show(_ status: Status) {
        self.status = status
        switch status {
        case .idle: statusLabel.stringValue = ""
        case .checking: statusLabel.stringValue = "Checking… The first time can take a minute, while it downloads."
        case .works(let tools):
            let count = tools.count
            statusLabel.stringValue = "It works: \(count) \(count == 1 ? "tool" : "tools") found."
        case .failed(let why): statusLabel.stringValue = why
        case .signIn(let why, _): statusLabel.stringValue = "\(why) Its page opens in a tab."
        case .problem(let why): statusLabel.stringValue = why
        }
        if case .works(let tools) = status { statusLabel.toolTip = tools.prefix(40).joined(separator: ", ") } else { statusLabel.toolTip = nil }
        let isBad = if case .failed = status { true } else if case .problem = status { true } else { false }
        statusLabel.textColor = (isBad ? AereTheme.Swatch.warningText : .inkSecondary).nsColor
        statusLabel.setAccessibilityLabel(statusLabel.stringValue)
        statusLabel.setAccessibilityValue(status.value)
        setBusy(status == .checking)
        let failed = if case .failed = status { true } else { false }
        saveButton.title = status.wantsSignIn ? (isEdit ? "Save and Sign In" : "Add and Sign In")
            : failed ? (isEdit ? "Save Anyway" : "Add Anyway") : (isEdit ? "Save" : "Add to Project")
        saveButton.setAccessibilityLabel(saveButton.title)
        checkButton.title = checked == nil ? "Check" : "Check Again"
        checkButton.setAccessibilityLabel(checkButton.title)
        superview?.needsLayout = true
        needsLayout = true
    }

    /// While it is tried or saved, what is in the card stays as it is.
    private func setBusy(_ isBusy: Bool) {
        self.isBusy = isBusy
        saveButton.isEnabled = !isBusy
        checkButton.isEnabled = !isBusy
        for field in [nameBox.field, targetBox.field] + keyRows.flatMap({ [$0.nameBox.field, $0.valueBox.field] }) { field.isEditable = !isBusy }
        keyRows.forEach { $0.removeButton.isEnabled = !isBusy }
    }

    @objc func checkClicked() { run(thenSave: false) }

    /// Adds it: a tool that wasn't checked as it stands is checked first, and one that doesn't work needs a second press.
    @objc func saveClicked() {
        guard !isBusy else { return }
        let draft = draft
        guard isChecked(draft) else { return run(thenSave: true) }
        if let why = problem?(draft) { return show(.problem(why)) }
        switch status {
        case .works(let tools): finish(draft, .init(tools: tools))
        case .failed(let why): finish(draft, .init(problem: why))
        case .signIn(let why, let challenge): finish(draft, .init(problem: why, signIn: challenge))
        case .idle, .checking, .problem: run(thenSave: true)
        }
    }

    private func run(thenSave: Bool) {
        let draft = draft
        guard !isBusy, let check else { return }
        if let why = problem?(draft) {
            checked = nil
            return show(.problem(why))
        }
        show(.checking)
        task = Task { @MainActor [weak self] in
            let found = await check(draft)
            guard let self, !Task.isCancelled else { return }
            self.checked = draft
            if let problem = found.problem, let signIn = found.signIn {
                self.show(.signIn(problem, signIn))
            } else {
                self.show(found.problem.map { Status.failed($0) } ?? .works(found.tools))
            }
            if thenSave, found.problem == nil { self.finish(draft, found) }
        }
    }

    /// Saves `draft`, the tool that was checked.
    private func finish(_ draft: ProjectToolDraft, _ found: ProjectToolStarter.Checked) {
        guard let save else { return }
        setBusy(true)
        task = Task { @MainActor [weak self] in
            let why = await save(draft, found)
            guard let self, !Task.isCancelled else { return }
            if let why {
                self.checked = nil
                self.show(.problem(why))
            } else {
                self.onSaved?()
            }
        }
    }

    @objc private func cancelClicked() { onCancel?() }

    /// Esc, Cancel or another card: the tool being tried is stopped, and typed keys don't stay in the fields.
    override func overlayDidDismiss() {
        task?.cancel()
        keyRows.forEach { $0.valueBox.field.stringValue = "" }
    }

    // MARK: Layout

    private func height(of label: NSTextField, width: CGFloat) -> CGFloat {
        label.stringValue.isEmpty ? 0 : ceil(label.sizeThatFits(NSSize(width: width, height: 200)).height)
    }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let width = min(480, maxWidth)
        let inner = width - AereTheme.shadowOffset - 2 - 2 * Self.padding
        let status = height(of: statusLabel, width: inner)
        var h = 16 + titleLabel.fittingSize.height + 14 + 44 + 44
        h += height(of: targetHint, width: inner) + 12 + CGFloat(keyRows.count) * 44
        if !addKeyButton.isHidden { h += 26 }
        if !keyRows.isEmpty { h += height(of: keyHint, width: inner) + 4 }
        h += 10 + (status == 0 ? 0 : status + 10) + 40 + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: width, height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        var y = r.minY
        nameBox.frame = NSRect(x: r.minX, y: y, width: r.width, height: 38)
        y += 44
        targetBox.frame = NSRect(x: r.minX, y: y, width: r.width, height: 38)
        y += 44
        let hint = height(of: targetHint, width: r.width)
        targetHint.frame = NSRect(x: r.minX, y: y, width: r.width, height: hint)
        y += hint + 12
        for row in keyRows {
            let nameWidth = floor((r.width - 36) * 0.42)
            row.nameBox.frame = NSRect(x: r.minX, y: y, width: nameWidth, height: 38)
            row.valueBox.frame = NSRect(x: r.minX + nameWidth + 6, y: y, width: r.width - 36 - nameWidth, height: 38)
            row.removeButton.frame = NSRect(x: r.maxX - 24, y: y + 7, width: 24, height: 24)
            y += 44
        }
        if !addKeyButton.isHidden {
            addKeyButton.frame = NSRect(x: r.minX - 4, y: y, width: addKeyButton.preferredWidth, height: 22)
            y += 26
        }
        keyHint.isHidden = keyRows.isEmpty
        if !keyRows.isEmpty {
            let height = height(of: keyHint, width: r.width)
            keyHint.frame = NSRect(x: r.minX, y: y, width: r.width, height: height)
            y += height + 4
        }
        y += 10
        let status = height(of: statusLabel, width: r.width)
        statusLabel.frame = NSRect(x: r.minX, y: y, width: r.width, height: status)
        if status > 0 { y += status + 10 }
        let save = saveButton.intrinsicContentSize, check = checkButton.intrinsicContentSize, cancel = cancelButton.intrinsicContentSize
        saveButton.frame = NSRect(x: r.maxX - save.width, y: y, width: save.width, height: save.height)
        cancelButton.frame = NSRect(x: saveButton.frame.minX - 8 - cancel.width, y: y, width: cancel.width, height: cancel.height)
        checkButton.frame = NSRect(x: r.minX, y: y, width: check.width, height: check.height)
    }
}
