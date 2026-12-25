//
//  ProjectInstructionsViews.swift
//  Aere Browser
//
//  (Project instructions, 2026-12-22) The Context tab's Instructions section: the person's words in a box
//  (`ProjectInstructionsRowView`), and the card that writes them (`ProjectInstructionsCard`). What the card says is what
//  happens: agents get exactly these words.
//

import AppKit
import Foundation

/// The first lines of the project's instructions. A click, or Edit… in its menu, opens the card.
final class ProjectInstructionsRowView: KeyedItemView {
    private let label = ScribbleLabels.body("", size: 14, swatch: .ink)

    init() {
        super.init(itemID: "instructions", kind: "instructions")
        ScribbleLabels.identify(self, "aere.context.instructions.text", label: "Instructions")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 8
        label.cell?.wraps = true
        label.cell?.truncatesLastVisibleLine = true
        label.setAccessibilityElement(false)
        addSubview(label)
        itemMenu = { [weak self] in
            var menu = ItemMenu()
            if let open = self?.onOpen { menu.open = [.init("Edit…", "aere.context.instructions.menu.edit", open)] }
            menu.delete = [.init("Delete Instructions", "aere.context.instructions.menu.delete") { [weak self] in self?.onDelete?() }]
            return menu
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var text: String { label.stringValue }

    func show(_ text: String) {
        guard text != label.stringValue else { return }
        label.stringValue = text
        setAccessibilityValue(text)
        needsLayout = true
    }

    func height(width: CGFloat) -> CGFloat {
        ceil(label.sizeThatFits(NSSize(width: width - 24, height: 400)).height) + 20
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onOpen else { return false }
        onOpen()
        return true
    }

    override func mouseUp(with event: NSEvent) {
        guard event.clickCount == 1, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onOpen?()
    }

    override func layout() {
        super.layout()
        label.frame = bounds.insetBy(dx: 12, dy: 10)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        // (Roomier project page) A flat tint, as every box on the page but the message box.
        ctx.addPath(CGPath(roundedRect: bounds, cornerWidth: 9, cornerHeight: 9, transform: nil))
        ctx.setFillColor(AereTheme.Swatch.field.cgColor(dark: AereTheme.Swatch.isDark(effectiveAppearance)))
        ctx.fillPath()
    }
}

/// "Instructions": what every chat in the project should know.
final class ProjectInstructionsCard: OverlayCardView {
    let bodyBox = ScribbleCodeBox(identifier: "aere.instructionsCard.body", placeholder: "Like: Keep posts short and friendly. Show me a draft before you post.",
                                  font: AereTheme.nsBodyFont(size: 13), scrolls: true)
    private let subtitle: NSTextField
    private let hint = ScribbleLabels.body("Agents get exactly these words when a chat starts. Aere adds nothing to them.", size: 11.5)
    let countLabel = ScribbleLabels.body("", size: 11.5)
    private let openChats = ScribbleLabels.body("Chats that are already open may keep the old words. Start a new chat to use these.", size: 11.5)
    let errorLabel = ScribbleLabels.body("", size: 11.5, swatch: .warningText)
    private(set) var saveButton: ScribbleNSButton!
    private(set) var cancelButton: ScribbleNSButton!
    /// Saves the words; why it couldn't (nil: saved).
    var save: ((String) -> String?)?
    var onSaved: (() -> Void)?

    init(project: String, text: String) {
        subtitle = ScribbleLabels.body("For every chat in \(project), with any agent.", size: 12.5)
        super.init(identifier: "aere.instructionsCard", title: "Instructions")
        bodyBox.text = text
        bodyBox.onChange = { [weak self] in self?.edited() }
        subtitle.lineBreakMode = .byTruncatingTail
        countLabel.alignment = .right
        for label in [hint, openChats, errorLabel] {
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = 3
            label.cell?.wraps = true
        }
        ScribbleLabels.identify(countLabel, "aere.instructionsCard.count")
        ScribbleLabels.identify(errorLabel, "aere.instructionsCard.error")
        saveButton = .make("Save", identifier: "aere.instructionsCard.save", style: .primary, target: self, action: #selector(saveClicked))
        cancelButton = .make("Cancel", identifier: "aere.instructionsCard.cancel", target: self, action: #selector(cancelClicked))
        [subtitle, bodyBox, hint, countLabel, openChats, errorLabel, saveButton, cancelButton].forEach(addSubview)
        openChats.isHidden = text.isEmpty
        edited()
        focus(bodyBox.field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func edited() {
        let count = bodyBox.text.count
        countLabel.stringValue = "\(count.formatted()) of \(ProjectInstructions.maxLength.formatted())"
        countLabel.setAccessibilityLabel(countLabel.stringValue)
        countLabel.textColor = (count > ProjectInstructions.maxLength ? AereTheme.Swatch.warningText : .inkSecondary).nsColor
        say(nil)
    }

    private func say(_ problem: String?) {
        guard errorLabel.stringValue != problem ?? "" else { return }
        errorLabel.stringValue = problem ?? ""
        errorLabel.setAccessibilityLabel(errorLabel.stringValue)
        superview?.needsLayout = true
        needsLayout = true
    }

    @objc func saveClicked() {
        // (What is being typed is in the field's editor until it ends.)
        let text = bodyBox.text
        if let why = ProjectInstructions.problem(text) ?? save?(text) { return say(why) }
        onSaved?()
    }

    @objc private func cancelClicked() { onCancel?() }

    // MARK: Layout

    private static let boxHeight: CGFloat = 220

    private func height(of label: NSTextField, width: CGFloat) -> CGFloat {
        label.isHidden || label.stringValue.isEmpty ? 0 : ceil(label.sizeThatFits(NSSize(width: width, height: 100)).height)
    }

    override func preferredSize(maxWidth: CGFloat) -> NSSize {
        let width = min(520, maxWidth), inner = width - AereTheme.shadowOffset - 2 - 2 * Self.padding
        var h = 16 + titleLabel.fittingSize.height + 14 + 24 + Self.boxHeight + 8 + height(of: hint, width: inner - 100) + 6
        for label in [openChats, errorLabel] {
            let height = height(of: label, width: inner)
            if height > 0 { h += height + 6 }
        }
        h += 6 + 40 + Self.padding + AereTheme.shadowOffset + 2
        return NSSize(width: width, height: h)
    }

    override func layout() {
        super.layout()
        let r = contentRect
        var y = r.minY - 4
        subtitle.frame = NSRect(x: r.minX, y: y, width: r.width, height: 18)
        y += 28
        bodyBox.frame = NSRect(x: r.minX, y: y, width: r.width, height: Self.boxHeight)
        y += Self.boxHeight + 8
        let hintHeight = height(of: hint, width: r.width - 100)
        hint.frame = NSRect(x: r.minX, y: y, width: r.width - 100, height: hintHeight)
        countLabel.frame = NSRect(x: r.maxX - 96, y: y, width: 96, height: 16)
        y += hintHeight + 6
        for label in [openChats, errorLabel] {
            let height = height(of: label, width: r.width)
            label.frame = NSRect(x: r.minX, y: y, width: r.width, height: height)
            if height > 0 { y += height + 6 }
        }
        y += 6
        let save = saveButton.intrinsicContentSize, cancel = cancelButton.intrinsicContentSize
        saveButton.frame = NSRect(x: r.maxX - save.width, y: y, width: save.width, height: save.height)
        cancelButton.frame = NSRect(x: saveButton.frame.minX - 8 - cancel.width, y: y, width: cancel.width, height: cancel.height)
    }
}

extension BrowserWindowController {
    func wireProjectInstructions(_ context: ProjectContextView) {
        context.onEditInstructions = { [weak self] in self?.editProjectInstructions() }
        context.onDeleteInstructions = { [weak self] in self?.deleteProjectInstructions() }
    }

    func editProjectInstructions() {
        guard let project = openProject, !project.isArchived else { return }
        let id = project.id, before = ProjectInstructions.text(in: id)
        let card = ProjectInstructionsCard(project: project.name, text: before)
        card.save = { text in
            guard AereProjects.project(id) != nil else { return "This project is gone." }
            return ProjectInstructions.save(text, in: id) ? nil : ProjectKit.saveFailure
        }
        card.onCancel = { [weak self] in self?.dismissOverlay() }
        card.onSaved = { [weak self] in
            guard let self else { return }
            self.dismissOverlay()
            let now = ProjectInstructions.text(in: id)
            guard now != before else { return self.refreshProjectDesk() }
            // Saved empty is deleted, and can be undone the same.
            if now.isEmpty { return self.deletedInstructions(before, of: id) }
            self.projectKitChanged(in: id, says: false)
            self.rootView.pageNotice.show("Saved. New chats in this project start with these words.", kind: .saved)
        }
        presentCard(card, .centered)
    }

    /// At once, with Undo.
    private func deleteProjectInstructions() {
        guard let project = openProjectID else { return }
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
