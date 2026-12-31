//
//  RemoteContextView.swift
//  Aere Browser
//
//  The `Context` tab of a project hosted on another Mac (`RemoteProjectView`). Reuses Aere's existing
//  Settings groups, rows, switches, pickers and buttons so remote projects look and work like local ones:
//  instructions, models, folders, tools/plugins/skills, agent items, memory notes, allowed rules,
//  agents-may-change + recent changes/undo, artifacts, and project actions (notifications, rename,
//  archive/unarchive, remove).
//

import AereAgentKit
import AppKit
import Foundation

@MainActor
final class RemoteContextView: FlippedDrawnView, NSTextViewDelegate {
    private let scroll = NSScrollView()
    private let document = FlippedView()
    private let loadingLabel = SettingsText.wrapping(ScribbleLabels.body("Loading project settings\u{2026}", size: 12.5))
    private var groups: [SettingsGroupView] = []
    private var observers: [NSObjectProtocol] = []

    private var machineID: UUID?
    private var projectID: UUID?
    private weak var link: RemoteMachineLink?
    private var settings: RemoteProjectSettings?
    private var savedInstructions = ""
    private var draftInstructions: String?
    private var instructionsView: NSTextView?
    private var saveInstructionsButton: ScribbleNSButton?
    private var isFollowingNotes = false
    private var isFetching = false

    var onOpenArtifact: ((RemoteArtifactItem) -> Void)?
    var onNotice: ((String) -> Void)?
    var onSaved: ((String) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ScribbleLabels.identify(self, "aere.remote.context", label: "Context")
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.scrollerStyle = .overlay
        scroll.documentView = document
        loadingLabel.alignment = .center
        [scroll, loadingLabel].forEach(addSubview)

        let center = NotificationCenter.default
        for name in [RemoteMachineLink.settingsDidChange, RemoteMachineLink.notesDidChange, RemoteMachineLink.artifactsDidChange] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let sender = note.object.map { ObjectIdentifier($0 as AnyObject) }
                let changedProject = note.userInfo?["project"] as? UUID
                MainActor.assumeIsolated {
                    guard let self, let link = self.link, sender == ObjectIdentifier(link) else { return }
                    if name == RemoteMachineLink.settingsDidChange, let changedProject, changedProject != self.projectID { return }
                    if let projectID = self.projectID, let latest = link.projectSettings[projectID] {
                        self.settings = latest
                    }
                    self.rebuild()
                }
            })
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        if isFollowingNotes { link?.unfollowNotes() }
    }

    func show(machine: UUID?, project: UUID?, link: RemoteMachineLink?) {
        let changed = machine != machineID || project != projectID || link !== self.link
        guard changed else {
            if let projectID, let latest = link?.projectSettings[projectID], latest != settings {
                settings = latest
                rebuild()
            }
            return
        }
        if isFollowingNotes {
            self.link?.unfollowNotes()
            isFollowingNotes = false
        }
        machineID = machine
        projectID = project
        self.link = link
        settings = project.flatMap { link?.projectSettings[$0] }
        savedInstructions = settings?.instructions ?? ""
        draftInstructions = nil
        isFetching = false
        if let link, link.isOn, link.capabilities.macSharesAll {
            link.followNotes()
            isFollowingNotes = true
        }
        reload()
    }

    func reload() {
        guard let projectID, let link else {
            settings = nil
            rebuild()
            return
        }
        guard link.isOn else {
            rebuild()
            return
        }
        guard link.capabilities.macSharesAll else {
            rebuild()
            return
        }
        guard !isFetching else { return }
        isFetching = true
        if settings == nil { rebuild() }
        link.fetchProjectSettings(projectID) { [weak self] fetched in
            guard let self, self.projectID == projectID else { return }
            self.isFetching = false
            if let fetched {
                self.settings = fetched
                self.savedInstructions = fetched.instructions
            }
            self.rebuild()
        }
    }

    private func press(_ make: @escaping (String) -> RemoteRequest, success: String? = nil, after: (() -> Void)? = nil) {
        guard let link else { return }
        link.press(make) { [weak self] problem in
            if let problem { self?.onNotice?(problem) } else {
                if let success { self?.onSaved?(success) }
                after?()
            }
        }
    }

    // MARK: Building rows

    private func rebuild() {
        groups.forEach { $0.removeFromSuperview() }
        groups = []
        instructionsView = nil
        saveInstructionsButton = nil

        guard let projectID, let machineID, let link else {
            loadingLabel.isHidden = true
            return
        }
        let remoteProject = link.project(projectID)
        if !link.capabilities.macSharesAll {
            loadingLabel.stringValue = "Update Aere on \(link.name) to view and edit project settings, models, notes and artifacts from here."
            loadingLabel.isHidden = false
            needsLayout = true
            return
        }
        guard let settings else {
            loadingLabel.stringValue = link.isOn ? "Loading project settings from \(link.name)\u{2026}" : "\(link.name) isn\u{2019}t reachable right now."
            loadingLabel.isHidden = false
            needsLayout = true
            return
        }
        loadingLabel.isHidden = true

        // 1. Instructions (preserve unsaved draft across background refreshes)
        let currentDraft = draftInstructions ?? settings.instructions
        let box = makeInstructionsBox(text: currentDraft)
        let saveButton = RemoteActionButton("Save", identifier: "aere.remote.context.instructions.save", style: .primary) { [weak self] in
            guard let self, let tv = self.instructionsView else { return }
            let text = tv.string
            let before = self.savedInstructions
            self.press({ .project(id: $0, .instruct(project: projectID, text, before: before)) }, success: "Saved instructions") { [weak self] in
                self?.savedInstructions = text
                self?.draftInstructions = nil
                self?.saveInstructionsButton?.isEnabled = false
            }
        }
        saveButton.isEnabled = currentDraft != savedInstructions
        self.saveInstructionsButton = saveButton
        let instructionsGroup = SettingsGroupView("Instructions", accessory: saveButton, [box])
        groups.append(instructionsGroup)

        // 2. Models
        if !settings.models.isEmpty {
            let modelRows = settings.models.enumerated().map { index, option -> SettingsRowView in
                let button = ScribbleMenuButton.flat(identifier: "aere.remote.context.model.\(index)", title: option.choice?.name ?? (option.value.isEmpty ? "Automatic" : option.value))
                button.usePopUpLook()
                button.menuProvider = { [weak self] in
                    let menu = NSMenu()
                    for (ci, choice) in option.choices.enumerated() {
                        let item = menu.addAction(choice.name, "aere.menu.remote.context.model.\(index).\(ci)") { [weak self] in
                            self?.press({ .project(id: $0, .model(project: projectID, option: option.id, value: choice.value)) }) { [weak self] in
                                self?.reload()
                            }
                        }
                        item.state = choice.value == option.value ? .on : .off
                        item.toolTip = choice.line
                    }
                    return menu
                }
                return SettingsRowView(rowID: "aere.remote.context.model.\(index)", label: option.name, controls: [button])
            }
            groups.append(SettingsGroupView("Models", modelRows))
        }

        // 3. Folders
        let addFolder = RemoteActionButton("Add Folder\u{2026}", identifier: "aere.remote.context.addFolder") { [weak self] in
            guard let self, let window = self.window else { return }
            RemoteFolderSheet.show(for: machineID, in: window, at: nil) { [weak self] folder in
                self?.press({ .project(id: $0, .folder(project: projectID, path: folder.path, .add)) }) { [weak self] in
                    self?.reload()
                }
            }
        }
        let folderList = settings.folders ?? []
        var folderBlocks: [any SettingsMeasured] = folderList.enumerated().map { index, folder in
            let notes: [NSTextField] = [SettingsText.note(folder.line + (folder.isMissing == true ? " \u{00B7} Missing" : ""))]
            notes[0].textColor = folder.isMissing == true ? AereTheme.Swatch.accent.nsColor : AereTheme.Swatch.inkSecondary.nsColor
            var controls: [NSView] = []
            if let ownCopy = folder.ownCopy {
                let modeButton = ScribbleMenuButton.flat(identifier: "aere.remote.context.folder.\(index).mode", title: ownCopy ? "Own copy" : "In place")
                modeButton.usePopUpLook()
                modeButton.menuProvider = { [weak self] in
                    let menu = NSMenu()
                    menu.addAction("Own copy per thread", "aere.menu.remote.folder.copy.\(index)") { [weak self] in
                        self?.press({ .project(id: $0, .folder(project: projectID, path: folder.path, .ownCopy(true))) }) { [weak self] in self?.reload() }
                    }.state = ownCopy ? .on : .off
                    menu.addAction("In place", "aere.menu.remote.folder.inplace.\(index)") { [weak self] in
                        self?.press({ .project(id: $0, .folder(project: projectID, path: folder.path, .ownCopy(false))) }) { [weak self] in self?.reload() }
                    }.state = ownCopy ? .off : .on
                    return menu
                }
                controls.append(modeButton)
            }
            let remove = RemoteActionButton("Remove", identifier: "aere.remote.context.folder.\(index).remove") { [weak self] in
                self?.press({ .project(id: $0, .folder(project: projectID, path: folder.path, .remove)) }) { [weak self] in self?.reload() }
            }
            controls.append(remove)
            return SettingsRowView(rowID: "aere.remote.context.folder.\(index)", label: folder.name, notes: notes, controls: controls)
        }
        if folderBlocks.isEmpty {
            folderBlocks = [SettingsRowView(rowID: "aere.remote.context.folders.empty", label: "No folders yet", notes: [SettingsText.note("Add a folder on \(link.name).")])]
        }
        groups.append(SettingsGroupView("Folders", accessory: addFolder, folderBlocks))

        // 4. Only in this project (plugins, tools, skills)
        if let parts = settings.parts, !parts.isEmpty {
            let partRows = parts.enumerated().map { index, part -> SettingsRowView in
                let toggle = RemoteSwitchToggle(identifier: "aere.remote.context.part.\(index).toggle", label: part.name, isOn: part.isOn) { [weak self] on in
                    self?.press({ .project(id: $0, .part(project: projectID, part: part.id, .turn(on: on))) }) { [weak self] in self?.reload() }
                }
                let remove = RemoteActionButton("Remove", identifier: "aere.remote.context.part.\(index).remove") { [weak self] in
                    self?.press({ .project(id: $0, .part(project: projectID, part: part.id, .remove)) }) { [weak self] in self?.reload() }
                }
                let note = SettingsText.note([part.kind.capitalized, part.line].filter { !$0.isEmpty }.joined(separator: " \u{00B7} "))
                if part.isProblem == true { note.textColor = AereTheme.Swatch.accent.nsColor }
                return SettingsRowView(rowID: "aere.remote.context.part.\(index)", label: part.name, notes: [note], controls: [toggle, remove],
                                       leading: kitIcon(part.picture, name: part.name, link: link))
            }
            groups.append(SettingsGroupView("Only in this project", partRows))
        }

        // 5. From your agents
        if let agentItems = settings.agentItems, !agentItems.isEmpty {
            let itemRows = agentItems.enumerated().map { index, item -> SettingsRowView in
                var controls: [NSView] = []
                if let isOn = item.isOn {
                    let toggle = RemoteSwitchToggle(identifier: "aere.remote.context.agentItem.\(index).toggle", label: item.name, isOn: isOn) { [weak self] on in
                        self?.press({ .project(id: $0, .agentItem(project: projectID, item: item.id, on: on)) }) { [weak self] in self?.reload() }
                    }
                    controls.append(toggle)
                }
                let agentsText = item.agents.map { AgentPaneAgentKind(rawValue: $0).map { AereAgent(kind: $0).displayName } ?? $0 }.joined(separator: ", ")
                let note = SettingsText.note([item.group.rawValue.capitalized, agentsText].filter { !$0.isEmpty }.joined(separator: " \u{00B7} "))
                return SettingsRowView(rowID: "aere.remote.context.agentItem.\(index)", label: item.name, notes: [note], controls: controls,
                                       leading: kitIcon(item.picture, name: item.name, link: link))
            }
            groups.append(SettingsGroupView("From your agents", itemRows))
        }

        // 6. Memory / Notes
        let projectNotes = link.notes?.projects?.first(where: { $0.id == projectID })?.notes ?? []
        let newNote = RemoteActionButton("New Note\u{2026}", identifier: "aere.remote.context.newNote") { [weak self] in
            self?.editNote(nil, owner: projectID)
        }
        var noteBlocks: [any SettingsMeasured] = projectNotes.enumerated().map { index, note in
            let open = RemoteActionButton("Edit", identifier: "aere.remote.context.note.\(index).edit") { [weak self] in
                self?.editNote(note, owner: projectID)
            }
            let del = RemoteActionButton("Delete", identifier: "aere.remote.context.note.\(index).delete") { [weak self] in
                self?.press({ .changeNote(id: $0, .delete(owner: projectID, file: note.file)) }, success: "Deleted \u{201C}\(note.name)\u{201D}")
            }
            let detail = SettingsText.note([note.isRule == true ? "Rule" : nil, note.line, note.by].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " \u{00B7} "))
            return SettingsRowView(rowID: "aere.remote.context.note.\(index)", label: note.name, notes: [detail], controls: [open, del])
        }
        if noteBlocks.isEmpty {
            noteBlocks = [SettingsRowView(rowID: "aere.remote.context.notes.empty", label: "No notes yet", notes: [SettingsText.note("Notes agents remember in this project.")])]
        }
        groups.append(SettingsGroupView("Memory", accessory: newNote, noteBlocks))

        // 7. Artifacts
        let artifactItems = link.artifacts[projectID] ?? []
        if !artifactItems.isEmpty {
            let artifactRows = artifactItems.enumerated().map { index, item -> SettingsRowView in
                let open = RemoteActionButton("Open", identifier: "aere.remote.context.artifact.\(index).open") { [weak self] in
                    self?.onOpenArtifact?(item)
                }
                let detail = SettingsText.note(["a\(item.number)", item.kind.capitalized, "v\(item.version)", item.by].filter { !$0.isEmpty }.joined(separator: " \u{00B7} "))
                return SettingsRowView(rowID: "aere.remote.context.artifact.\(index)", label: item.title, notes: [detail], controls: [open])
            }
            groups.append(SettingsGroupView("Artifacts", artifactRows))
        }

        // 8. Allowed rules & Agents may change
        if let allowed = settings.allowed, !allowed.isEmpty {
            let rows = allowed.enumerated().map { index, rule -> SettingsRowView in
                let revoke = RemoteActionButton("Revoke", identifier: "aere.remote.context.allowed.\(index).revoke") { [weak self] in
                    self?.press({ .project(id: $0, .disallow(project: projectID, rule: rule.id)) }) { [weak self] in self?.reload() }
                }
                return SettingsRowView(rowID: "aere.remote.context.allowed.\(index)", label: rule.name, controls: [revoke])
            }
            groups.append(SettingsGroupView("Allowed without asking", rows))
        }

        if let mayRaw = settings.agentsMay, let current = RemoteProjectSettings.AgentsMay(rawValue: mayRaw) {
            let picker = ScribbleMenuButton.flat(identifier: "aere.remote.context.agentsMay", title: current.name)
            picker.usePopUpLook()
            picker.menuProvider = { [weak self] in
                let menu = NSMenu()
                for (index, mode) in RemoteProjectSettings.AgentsMay.allCases.enumerated() {
                    menu.addAction(mode.name, "aere.menu.remote.agentsMay.\(index)") { [weak self] in
                        self?.press({ .project(id: $0, .agentsMay(project: projectID, mode.rawValue)) }) { [weak self] in self?.reload() }
                    }.state = mode == current ? .on : .off
                }
                return menu
            }
            var changeBlocks: [any SettingsMeasured] = [
                SettingsRowView(rowID: "aere.remote.context.agentsMay", label: "Agents may change project", controls: [picker]),
            ]
            for (index, change) in (settings.changes ?? []).prefix(8).enumerated() {
                let button = RemoteActionButton(change.isUndone ? "Put Back" : "Undo", identifier: "aere.remote.context.change.\(index)") { [weak self] in
                    self?.press({ .project(id: $0, .agentChange(project: projectID, change: change.id, isUndone: !change.isUndone)) }) { [weak self] in self?.reload() }
                }
                changeBlocks.append(SettingsRowView(rowID: "aere.remote.context.change.\(index)", label: change.title,
                                                    notes: [SettingsText.note(change.by)], controls: [button]))
            }
            groups.append(SettingsGroupView("Changes", changeBlocks))
        }

        // 9. Project actions
        let muteToggle = RemoteSwitchToggle(identifier: "aere.remote.context.notifications", label: "Notifications", isOn: remoteProject?.isMuted != true) { [weak self] on in
            self?.press({ .project(id: $0, .mute(project: projectID, !on)) })
        }
        let renameButton = RemoteActionButton("Rename\u{2026}", identifier: "aere.remote.context.rename") { [weak self] in
            guard let self, let window = self.window, let name = remoteProject?.name else { return }
            RemoteSettings.askName("Rename \(name)", note: "It is called that on \(link.name) and on every device that opens it.", name: name, in: window) { [weak self] newName in
                self?.press({ .project(id: $0, .rename(project: projectID, name: newName)) })
            }
        }
        let archiveButton = RemoteActionButton("Archive", identifier: "aere.remote.context.archive") { [weak self] in
            self?.press({ .project(id: $0, .archive(project: projectID)) }, success: "Archived on \(link.name)")
        }
        weak var removeButtonRef: RemoteActionButton?
        let removeButton = RemoteActionButton("Remove\u{2026}", identifier: "aere.remote.context.remove") { [weak self] in
            guard let self, let known = remoteProject, let anchor = removeButtonRef else { return }
            ItemDeleteConfirm.ask("Remove \(known.name)? Its chats go from \(link.name). The folder and copies with unsaved work stay.",
                                  identifier: "aere.remote.context.removeConfirm", deleteTitle: "Remove", at: anchor) { [weak self] in
                self?.press({ .project(id: $0, .remove(project: projectID)) })
            }
        }
        removeButtonRef = removeButton
        groups.append(SettingsGroupView("Project", [
            SettingsRowView(rowID: "aere.remote.context.notifications", label: "Notifications", controls: [muteToggle]),
            SettingsRowView(rowID: "aere.remote.context.actions", label: remoteProject?.name ?? "Project", controls: [renameButton, archiveButton, removeButton]),
        ]))

        groups.forEach(document.addSubview)
        needsLayout = true
    }

    private func makeInstructionsBox(text: String) -> RemoteInstructionsBlock {
        let block = RemoteInstructionsBlock(text: text)
        block.textView.delegate = self
        instructionsView = block.textView
        return block
    }

    private func kitIcon(_ picture: RemoteKitPicture?, name: String, link: RemoteMachineLink) -> NSView? {
        guard let picture else { return nil }
        if let key = picture.key, let found = link.kitPictures[key],
           let cgImage = found.image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return RemoteKitTileView(name: name, image: cgImage, isWhole: found.isWhole)
        }
        if picture.drawing == .letter {
            return RemoteKitTileView(name: name, image: nil, isWhole: false)
        }
        let glyph: ScribbleGlyph = switch picture.drawing {
        case .skill: .reader
        case .command: .terminal
        case .helper: .agent
        case .plug, .letter: .plug
        }
        return RemoteGlyphIconView(glyph)
    }

    private func editNote(_ note: RemoteNote?, owner: UUID) {
        guard let window, let link else { return }
        if let note {
            link.fetchNote(owner: owner, file: note.file) { [weak self] body in
                guard let self, let window = self.window else { return }
                self.presentNoteEditor(title: note.name, body: body ?? "", file: note.file, owner: owner, was: body, in: window)
            }
        } else {
            presentNoteEditor(title: "", body: "", file: nil, owner: owner, was: nil, in: window)
        }
    }

    private func presentNoteEditor(title: String, body: String, file: String?, owner: UUID, was: String?, in window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = file == nil ? "New Note" : "Edit Note"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let stack = NSStackView(frame: NSRect(x: 0, y: 0, width: 380, height: 196))
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        let titleField = NSTextField(string: title)
        titleField.placeholderString = "Title"
        ScribbleLabels.identify(titleField, "aere.remote.note.title", label: "Note title")
        titleField.frame = NSRect(x: 0, y: 0, width: 380, height: 24)
        titleField.widthAnchor.constraint(equalToConstant: 380).isActive = true
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 380, height: 160))
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.widthAnchor.constraint(equalToConstant: 380).isActive = true
        scrollView.heightAnchor.constraint(equalToConstant: 160).isActive = true
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 364, height: 160))
        ScribbleLabels.identify(textView, "aere.remote.note.body", label: "Note body")
        textView.string = body
        textView.font = AereTheme.nsBodyFont(size: 13)
        textView.isRichText = false
        textView.autoresizingMask = [.width]
        scrollView.documentView = textView
        stack.addArrangedSubview(titleField)
        stack.addArrangedSubview(scrollView)
        alert.accessoryView = stack
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            let name = titleField.stringValue
            let text = textView.string
            MainActor.assumeIsolated {
                self?.press({ .changeNote(id: $0, .save(owner: owner, file: file, name: name, text: text, was: was)) }, success: "Saved note")
            }
        }
    }

    func textDidChange(_ notification: Notification) {
        guard notification.object as? NSTextView === instructionsView else { return }
        let text = instructionsView?.string ?? ""
        draftInstructions = text == savedInstructions ? nil : text
        saveInstructionsButton?.isEnabled = text != savedInstructions
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        let width = max(120, scroll.contentSize.width)
        let pad: CGFloat = 14
        var y: CGFloat = 12
        for group in groups {
            let height = group.height(forWidth: width - 2 * pad)
            group.frame = NSRect(x: pad, y: y, width: width - 2 * pad, height: height)
            y += height + 16
        }
        document.frame = NSRect(x: 0, y: 0, width: width, height: max(y + 16, scroll.contentSize.height))
        loadingLabel.frame = NSRect(x: 24, y: 48, width: max(80, bounds.width - 48), height: 80)
    }
}

private final class RemoteInstructionsBlock: FlippedDrawnView, SettingsMeasured {
    private let scroll = NSScrollView()
    let textView = NSTextView()

    init(text: String) {
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        textView.string = text
        textView.font = AereTheme.nsBodyFont(size: 13)
        textView.textColor = AereTheme.Swatch.ink.nsColor
        textView.drawsBackground = false
        textView.isRichText = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 8, height: 8)
        ScribbleLabels.identify(textView, "aere.remote.context.instructions", label: "Instructions")
        scroll.documentView = textView
        addSubview(scroll)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func height(forWidth width: CGFloat) -> CGFloat { 112 }

    override func layout() {
        super.layout()
        let frame = bounds.insetBy(dx: 4, dy: 4)
        scroll.frame = frame.isNull || frame.isEmpty ? .zero : frame
        textView.frame.size.width = scroll.contentSize.width
    }
}

private final class RemoteActionButton: ScribbleNSButton {
    private let onPress: () -> Void
    init(_ title: String, identifier: String, style: Style = .secondary, onPress: @escaping () -> Void) {
        self.onPress = onPress
        super.init(frame: .zero)
        self.style = style
        self.title = title
        setButtonType(.momentaryChange)
        isBordered = false
        focusRingType = .none
        target = self
        action = #selector(pressed)
        ScribbleLabels.identify(self, identifier, label: title)
        frame.size = intrinsicContentSize
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    @objc private func pressed() { onPress() }
}

private final class RemoteSwitchToggle: ScribbleToggle {
    private let onToggle: (Bool) -> Void
    init(identifier: String, label: String, isOn: Bool, onToggle: @escaping (Bool) -> Void) {
        self.onToggle = onToggle
        super.init(identifier: identifier, label: label, isOn: isOn)
        look = .onOff
        target = self
        action = #selector(flipped)
        frame.size = intrinsicContentSize
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    @objc private func flipped() { onToggle(isOn) }
}

final class RemoteKitTileView: FlippedDrawnView {
    private let name: String
    private let image: CGImage?
    private let isWhole: Bool

    init(name: String, image: CGImage?, isWhole: Bool) {
        self.name = name
        self.image = image
        self.isWhole = isWhole
        super.init(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override var intrinsicContentSize: NSSize { NSSize(width: 22, height: 22) }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        guard ScribblePen.isFiniteRect(rect), rect.width > 0, rect.height > 0,
              let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        if let image {
            ProjectPluginPicture.draw(ctx, image: image, fillsTile: isWhole, in: rect, dark: dark)
        } else {
            ProjectPluginPicture.draw(ctx, name, logo: nil, in: rect, dark: dark)
        }
    }
}

final class RemoteGlyphIconView: FlippedDrawnView {
    private let glyph: ScribbleGlyph
    init(_ glyph: ScribbleGlyph) {
        self.glyph = glyph
        super.init(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override var intrinsicContentSize: NSSize { NSSize(width: 20, height: 20) }
    override func draw(_ dirtyRect: NSRect) {
        let inset = bounds.insetBy(dx: 2, dy: 2)
        guard ScribblePen.isFiniteRect(inset), let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.addPath(glyph.path(in: inset, seed: AereTheme.seed(for: glyph.rawValue)))
        ctx.setStrokeColor(AereTheme.Swatch.inkSecondary.cgColor(dark: dark))
        ctx.setLineWidth(1.4)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }
}
