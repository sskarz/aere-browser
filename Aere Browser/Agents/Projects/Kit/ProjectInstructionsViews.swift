//
//  ProjectInstructionsViews.swift
//  Aere Browser
//
//  (Project instructions, 2026-12-22) Where the person writes what every chat of the project should know: a box in the project's
//  settings (`ProjectSettingsCard`), with Save once something in it changed. What it says is what happens: agents get exactly
//  these words.
//

import AppKit
import Foundation

/// The box with the project's instructions, how long they are, and Save.
final class ProjectInstructionsBox: FlippedDrawnView, SettingsMeasured {
    let bodyBox = ScribbleCodeBox(identifier: "aere.context.instructions.body", placeholder: "Like: Keep posts short and friendly. Show me a draft before you post.",
                                  font: AereTheme.nsBodyFont(size: 14), scrolls: true)
    let countLabel = ScribbleLabels.body("", size: 12)
    let errorLabel = SettingsText.note("")
    private(set) var saveButton: ScribbleNSButton!
    /// What the project had when it was last looked at.
    private(set) var before = ""
    /// Saves the words; why it couldn't (nil: saved).
    var save: ((_ text: String, _ before: String) -> String?)?
    var maxLength = ProjectInstructions.maxLength { didSet { if maxLength != oldValue { showState() } } }
    private(set) var isReadOnly = false

    init() {
        super.init(frame: .zero)
        bodyBox.onChange = { [weak self] in self?.edited() }
        ScribbleLabels.identify(countLabel, "aere.context.instructions.count")
        ScribbleLabels.identify(errorLabel, "aere.context.instructions.error")
        errorLabel.textColor = AereTheme.Swatch.warningText.nsColor
        saveButton = .flat("Save", identifier: "aere.context.instructions.save", style: .primary, target: self, action: #selector(saveClicked))
        let parts: [NSView] = [bodyBox, countLabel, errorLabel, saveButton]
        parts.forEach(addSubview)
        edited()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var isEdited: Bool { !isReadOnly && bodyBox.text != before }

    /// The project's words now. What the person is writing stays.
    func apply(_ text: String, isReadOnly: Bool) {
        self.isReadOnly = isReadOnly
        bodyBox.field.isEditable = !isReadOnly
        guard text != before else { return showState() }
        // (Written over somewhere else while this is being written: Save says so first.)
        guard !isEdited || bodyBox.text == text else { return }
        before = text
        bodyBox.text = text
        edited()
    }

    /// Words that weren't saved yet, and what the project had when they were begun.
    struct Draft {
        let text: String
        let before: String
    }

    var unsaved: Draft? { bodyBox.text == before ? nil : Draft(text: bodyBox.text, before: before) }

    /// Back in the box. (Written over somewhere else since: Save says so first.)
    func take(_ draft: Draft) {
        before = draft.before
        bodyBox.text = draft.text
        edited()
    }

    func say(_ problem: String?) {
        guard errorLabel.stringValue != problem ?? "" else { return }
        errorLabel.stringValue = problem ?? ""
        errorLabel.setAccessibilityLabel(errorLabel.stringValue)
        settingsHeightChanged()
    }

    private func edited() {
        say(nil)
        showState()
    }

    private func showState() {
        let count = bodyBox.text.count
        countLabel.stringValue = "\(count.formatted()) of \(maxLength.formatted())"
        countLabel.setAccessibilityLabel(countLabel.stringValue)
        countLabel.textColor = (count > maxLength ? AereTheme.Swatch.warningText : .settingsInkSecondary).nsColor
        guard saveButton.isHidden == isEdited else { return }
        saveButton.isHidden = !isEdited
        if isEdited, window != nil, let run = InkSettle(in: self) {
            run.fadeIn(saveButton)
            run.start()
        }
    }

    private func problem(for text: String) -> String? {
        if maxLength == ProjectInstructions.maxLength { return ProjectInstructions.problem(text) }
        let extra = text.count - maxLength
        if extra > 0 { return "That\u{2019}s \(extra) \(extra == 1 ? "character" : "characters") too many." }
        return text.contains("\0") ? "There is a hidden character in it. Paste it as plain text." : nil
    }

    @objc func saveClicked() {
        guard isEdited else { return }
        // (What is being typed is in the field's editor until it ends.)
        let text = bodyBox.text
        if let why = problem(for: text) ?? save?(text, before) { return say(why) }
    }

    /// Saved, or looked at again: these are the project's words now.
    func settle(on text: String, replacesDraft: Bool = true) {
        before = text
        if replacesDraft { bodyBox.text = text }
        edited()
    }

    /// ⌘Return saves, also from the text, where Return is a new line.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        guard isReturn, isEdited, event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
              !isHiddenOrHasHiddenAncestor, window?.isKeyWindow == true else { return super.performKeyEquivalent(with: event) }
        saveClicked()
        return true
    }

    // MARK: Layout

    private static let boxHeight: CGFloat = 176, edge: CGFloat = 12

    func height(forWidth width: CGFloat) -> CGFloat {
        let error = SettingsText.height(errorLabel, width - 2 * Self.edge)
        return Self.edge + Self.boxHeight + 8 + (error == 0 ? 0 : error + 6) + 30 + 8
    }

    override func layout() {
        super.layout()
        let edge = Self.edge, width = bounds.width - 2 * edge
        var y = edge
        bodyBox.frame = NSRect(x: edge, y: y, width: width, height: Self.boxHeight)
        y += Self.boxHeight + 8
        let error = SettingsText.height(errorLabel, width)
        errorLabel.frame = NSRect(x: edge, y: y, width: width, height: error)
        if error > 0 { y += error + 6 }
        let size = saveButton.intrinsicContentSize
        countLabel.frame = NSRect(x: edge + 2, y: y + 6, width: max(0, width - size.width - 10), height: 18)
        saveButton.frame = NSRect(x: bounds.width - edge - size.width, y: y + (30 - size.height) / 2, width: size.width, height: size.height)
    }
}

extension BrowserWindowController {
    func wireProjectInstructions(_ context: ProjectContextActions) {
        context.onSaveInstructions = { [weak self] text, before in self?.saveProjectInstructions(text, before: before) }
        context.onDeleteInstructions = { [weak self] in self?.deleteProjectInstructions() }
    }

    private func saveProjectInstructions(_ text: String, before: String) -> String? {
        guard let id = openProjectID, AereProjects.project(id) != nil else { return "This project is gone." }
        let box = projectSettingsCard?.instructions
        // (iPhone, 2026-12-25) On a phone, or in another window.
        let now = ProjectInstructions.text(in: id)
        guard now == before || now == text else {
            box?.settle(on: now, replacesDraft: false)
            return "They were changed somewhere else meanwhile. Save again to replace them."
        }
        guard ProjectInstructions.save(text, in: id) else { return ProjectKit.saveFailure }
        let saved = ProjectInstructions.text(in: id)
        box?.settle(on: saved)
        guard saved != now else {
            refreshProjectDesk()
            return nil
        }
        // Saved empty is deleted, and can be undone the same.
        if saved.isEmpty {
            deletedInstructions(now, of: id)
        } else {
            projectKitChanged(in: id, says: false)
            rootView.pageNotice.show("Saved. New chats in this project start with these words.", kind: .saved)
        }
        return nil
    }

    /// At once, with Undo.
    private func deleteProjectInstructions() {
        guard let project = openProjectID, openProject?.isArchived == false else { return }
        let text = ProjectInstructions.text(in: project)
        guard !text.isEmpty else { return }
        guard ProjectInstructions.save("", in: project) else { return rootView.pageNotice.show(ProjectKit.saveFailure, kind: .problem) }
        deletedInstructions(text, of: project)
    }

    private func deletedInstructions(_ text: String, of project: UUID) {
        projectKitChanged(in: project, says: false)  // (the Undo note stands there)
        ItemUndoToast.show("Deleted the project’s instructions", in: window,
                           failure: AereProjects.project(project) == nil ? "The project is gone" : "The project has new instructions now") { [weak self] in
            guard AereProjects.project(project) != nil, ProjectInstructions.text(in: project).isEmpty,
                  ProjectInstructions.save(text, in: project) else { return false }
            self?.projectKitChanged(in: project, says: false)
            return true
        }
    }
}
